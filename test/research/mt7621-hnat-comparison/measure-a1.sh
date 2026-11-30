#!/bin/bash
# Phase VIII-A A1 HNAT-enabled matched measurement matrix.
#
# Usage:
#   ERX_HOST=ubnt@<router> ./measure-a1.sh [tcp|udp|sw|all] [outdir]
#
# Requires the Phase VII research topology (p7a, p7b, vxres7) and the endpoint
# tools built under <outdir>/bin. The script starts an iperf3 server in p7b,
# runs TCP and sequence-numbered UDP cases, and records per-case ER-X counter
# and per-CPU deltas. It makes no configuration change.

set -u

ERX_HOST=${ERX_HOST:-}
MODE=${1:-all}
STATE=${STATE:-A1}
HERE=$(cd "$(dirname "$0")" && pwd)
OUTDIR=${2:-"$HERE/evidence/phase8a"}
RAW=$OUTDIR/raw
BIN=$OUTDIR/bin
CSV=$OUTDIR/$(printf '%s' "$STATE" | tr '[:upper:]' '[:lower:]')-results.csv

mkdir -p "$RAW" "$BIN"

if [ -z "$ERX_HOST" ]; then
    printf '%s\n' "ERX_HOST is required" >&2
    exit 1
fi
if [ "$(id -u)" -eq 0 ]; then
    run() { "$@"; }
else
    run() { sudo -n "$@"; }
fi
command -v jq >/dev/null 2>&1 || { printf '%s\n' "jq is required" >&2; exit 1; }

build() {
    cc -O2 -Wall -Wextra -o "$BIN/seqgen" "$HERE/endpoint/seqgen.c" || exit 1
    cc -O2 -Wall -Wextra -o "$BIN/seqrecv" "$HERE/endpoint/seqrecv.c" || exit 1
}

erx_counters() {
    local out=$1
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n bash -s' >"$out" 2>/dev/null <<'EOS'
echo __BEGIN__
ip netns exec vxres7 cat /sys/class/net/mv7/statistics/rx_packets
ip netns exec vxres7 cat /sys/class/net/mv7/statistics/tx_packets
cat /sys/class/net/eth1/statistics/rx_packets
cat /sys/class/net/eth1/statistics/tx_packets
cat /sys/class/net/switch0.65/statistics/rx_packets
cat /sys/class/net/switch0.65/statistics/tx_packets
cat /sys/class/net/itf0/statistics/rx_dropped
awk 'function h2d(h, i,n,c) { n=0; for (i=1; i<=length(h); i++) { c=index("0123456789abcdef", tolower(substr(h,i,1))); if (c>0) n=n*16+c-1 } return n } { d+=h2d($2); s+=h2d($3) } END { print d; print s }' /proc/net/softnet_stat
awk '/MemAvailable/{print $2}' /proc/meminfo
grep '^cpu' /proc/stat
echo __END__
EOS
}

counter() {
    awk -v n="$1" '/__BEGIN__/{f=1; next} /__END__/{f=0} f && ++i==n {print; exit}' "$2"
}

cpu_busy() {
    local label=$1 before=$2 after=$3
    awk -v l="$label" '
        NR==FNR { if ($1==l) { for (i=2;i<=9;i++) b[i]=$i } next }
        $1==l { for (i=2;i<=9;i++) a[i]=$i }
        END {
            tb=0; ta=0
            for (i=2;i<=9;i++) { tb+=b[i]; ta+=a[i] }
            ib=b[4]+b[5]; ia=a[4]+a[5]
            dt=ta-tb; di=ia-ib
            printf "%.1f", (dt>0) ? 100*(dt-di)/dt : 0
        }' "$before" "$after"
}

cpu_delta() {
    local label=$1 before=$2 after=$3
    awk -v l="$label" '
        NR==FNR { if ($1==l) { for (i=2;i<=9;i++) b[i]=$i } next }
        $1==l { for (i=2;i<=9;i++) a[i]=$i }
        END {
            tb=0; ta=0
            for (i=2;i<=9;i++) { tb+=b[i]; ta+=a[i] }
            ib=b[4]+b[5]; ia=a[4]+a[5]
            dt=ta-tb; di=ia-ib
            printf "%.0f", 100*(dt-di)
        }' "$before" "$after"
}

tcp_case() {
    local case=$1 family=$2 flows=$3 direction=$4 rep=$5
    local addr json err
    if [ "$family" = 4 ]; then addr=203.0.113.2; else addr=2001:db8:7b::2; fi
    json=$RAW/$case-r$rep.json
    err=$RAW/$case-r$rep.err
    local args=(-c "$addr" -t 8 -P "$flows" --json)
    [ "$family" = 6 ] && args=(-6 "${args[@]}")
    [ "$direction" = reverse ] && args+=(-R)
    run ip netns exec p7a iperf3 "${args[@]}" >"$json" 2>"$err"
    printf '%s %s %s\n' \
        "$(jq -r '.end.sum_sent.bits_per_second // 0' "$json")" \
        "$(jq -r '.end.sum_received.bits_per_second // 0' "$json")" \
        "$(jq -r '.end.sum_sent.retransmits // 0' "$json")"
}

udp_case() {
    local case=$1 family=$2 size=$3 pps=$4 options=$5 rep=$6
    local addr port rpid sent recv
    if [ "$family" = 4 ]; then addr=203.0.113.2; else addr=2001:db8:7b::2; fi
    port=$((21000 + (RANDOM % 2000)))
    local rargs=(-4 -p "$port" -t 7 -q)
    local sargs=(-4 -d "$addr" -p "$port" -l "$size" -t 5 -r "$pps")
    if [ "$family" = 6 ]; then
        rargs=(-6 "${rargs[@]:1}")
        sargs=(-6 "${sargs[@]:1}")
    fi
    [ "$options" = 1 ] && sargs+=(-o 1)
    run ip netns exec p7b "$BIN/seqrecv" "${rargs[@]}" >"$RAW/$case-r$rep.recv" 2>&1 &
    rpid=$!
    sleep 0.3
    run ip netns exec p7a "$BIN/seqgen" "${sargs[@]}" >"$RAW/$case-r$rep.sent" 2>&1
    wait "$rpid" 2>/dev/null || true
    sent=$(sed -n 's/.*sent=\([0-9]*\).*/\1/p' "$RAW/$case-r$rep.sent")
    recv=$(sed -n 's/.*received=\([0-9]*\).*/\1/p' "$RAW/$case-r$rep.recv")
    printf '%s %s\n' "${sent:-0}" "${recv:-0}"
}

measure() {
    local case=$1 family=$2 proto=$3 size=$4 flows=$5 direction=$6 pps=$7 options=$8 rep=$9
    local before=$RAW/$case-r$rep.before after=$RAW/$case-r$rep.after
    local sent=0 recv=0 retrans=0 offered_bps=0 received_bps=0
    local target_pps=0 sent_pps=0 recv_pps=0 loss=0
    erx_counters "$before"
    case "$proto" in
        tcp)
            read -r offered_bps received_bps retrans < <(tcp_case "$case" "$family" "$flows" "$direction" "$rep")
            ;;
        udp)
            read -r sent recv < <(udp_case "$case" "$family" "$size" "$pps" "$options" "$rep")
            target_pps=$pps
            sent_pps=$(awk -v s="$sent" 'BEGIN{printf "%.0f", s/5}')
            recv_pps=$(awk -v r="$recv" 'BEGIN{printf "%.0f", r/5}')
            offered_bps=$(awk -v p="$sent_pps" -v l="$size" 'BEGIN{printf "%.0f", p*l*8}')
            received_bps=$(awk -v p="$recv_pps" -v l="$size" 'BEGIN{printf "%.0f", p*l*8}')
            [ "$sent" -gt 0 ] && loss=$(awk -v s="$sent" -v r="$recv" 'BEGIN{printf "%.2f", 100*(s-r)/s}')
            ;;
        sw)
            read -r sent recv < <(udp_case "$case" "$family" "$size" "$pps" 1 "$rep")
            target_pps=$pps
            sent_pps=$(awk -v s="$sent" 'BEGIN{printf "%.0f", s/5}')
            recv_pps=$(awk -v r="$recv" 'BEGIN{printf "%.0f", r/5}')
            offered_bps=$(awk -v p="$sent_pps" -v l="$size" 'BEGIN{printf "%.0f", p*l*8}')
            received_bps=$(awk -v p="$recv_pps" -v l="$size" 'BEGIN{printf "%.0f", p*l*8}')
            [ "$sent" -gt 0 ] && loss=$(awk -v s="$sent" -v r="$recv" 'BEGIN{printf "%.2f", 100*(s-r)/s}')
            ;;
    esac
    erx_counters "$after"
    local mv7rx mv7tx ethrx ethetx swrx swtx itfd sn_drop sn_sq mem minmem
    mv7rx=$(( $(counter 1 "$after") - $(counter 1 "$before") ))
    mv7tx=$(( $(counter 2 "$after") - $(counter 2 "$before") ))
    ethrx=$(( $(counter 3 "$after") - $(counter 3 "$before") ))
    ethetx=$(( $(counter 4 "$after") - $(counter 4 "$before") ))
    swrx=$(( $(counter 5 "$after") - $(counter 5 "$before") ))
    swtx=$(( $(counter 6 "$after") - $(counter 6 "$before") ))
    itfd=$(( $(counter 7 "$after") - $(counter 7 "$before") ))
    sn_drop=$(( $(counter 8 "$after") - $(counter 8 "$before") ))
    sn_sq=$(( $(counter 9 "$after") - $(counter 9 "$before") ))
    mem=$(counter 10 "$after"); minmem=$(counter 10 "$before")
    [ "$mem" -lt "$minmem" ] && minmem=$mem
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
        "$case" "$STATE" "$family" "$proto" "$size" "$flows" "$direction" "$target_pps" \
        "$sent" "$recv" "$sent_pps" "$recv_pps" "$offered_bps" "$received_bps" "$loss" "$retrans" \
        "$mv7rx" "$mv7tx" "$ethrx" "$ethetx" "$swrx" "$swtx" "$itfd" "$sn_drop" "$sn_sq" \
        "$(cpu_busy cpu "$before" "$after")" "$(cpu_busy cpu0 "$before" "$after")" \
        "$(cpu_busy cpu1 "$before" "$after")" "$(cpu_busy cpu2 "$before" "$after")" \
        "$(cpu_busy cpu3 "$before" "$after")" "$minmem" "$rep" \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >>"$CSV"
    printf '%s r%s family=%s proto=%s size=%s flows=%s dir=%s sent=%s recv=%s loss=%s%%\n' \
        "$case" "$rep" "$family" "$proto" "$size" "$flows" "$direction" "$sent" "$recv" "$loss"
}

tcp_matrix() {
    local rep
    for rep in 1 2 3; do
        measure tcp4-f1-fwd 4 tcp 0 1 forward 0 0 "$rep"
        measure tcp4-f4-fwd 4 tcp 0 4 forward 0 0 "$rep"
        measure tcp4-f1-rev 4 tcp 0 1 reverse 0 0 "$rep"
        measure tcp6-f1-fwd 6 tcp 0 1 forward 0 0 "$rep"
        measure tcp6-f4-fwd 6 tcp 0 4 forward 0 0 "$rep"
        measure tcp6-f1-rev 6 tcp 0 1 reverse 0 0 "$rep"
    done
}

udp_matrix() {
    local rep
    for rep in 1 2 3; do
        measure udp4-64-20k 4 udp 64 1 forward 20000 0 "$rep"
        measure udp4-64-40k 4 udp 64 1 forward 40000 0 "$rep"
        measure udp4-512-20k 4 udp 512 1 forward 20000 0 "$rep"
        measure udp4-512-40k 4 udp 512 1 forward 40000 0 "$rep"
        measure udp4-1400-20k 4 udp 1400 1 forward 20000 0 "$rep"
        measure udp4-1400-30k 4 udp 1400 1 forward 30000 0 "$rep"
        measure udp6-64-20k 6 udp 64 1 forward 20000 0 "$rep"
        measure udp6-64-40k 6 udp 64 1 forward 40000 0 "$rep"
        measure udp6-512-20k 6 udp 512 1 forward 20000 0 "$rep"
        measure udp6-512-40k 6 udp 512 1 forward 40000 0 "$rep"
        measure udp6-1400-20k 6 udp 1400 1 forward 20000 0 "$rep"
        measure udp6-1400-30k 6 udp 1400 1 forward 30000 0 "$rep"
    done
}

b_matrix() {
    local rep
    for rep in 1 2; do
        measure tcp4-f1-fwd 4 tcp 0 1 forward 0 0 "$rep"
        measure tcp4-f4-fwd 4 tcp 0 4 forward 0 0 "$rep"
        measure tcp6-f1-fwd 6 tcp 0 1 forward 0 0 "$rep"
        measure tcp6-f4-fwd 6 tcp 0 4 forward 0 0 "$rep"
        measure udp4-64-20k 4 udp 64 1 forward 20000 0 "$rep"
        measure udp4-512-20k 4 udp 512 1 forward 20000 0 "$rep"
        measure udp4-1400-20k 4 udp 1400 1 forward 20000 0 "$rep"
        measure udp6-64-20k 6 udp 64 1 forward 20000 0 "$rep"
        measure udp6-512-20k 6 udp 512 1 forward 20000 0 "$rep"
        measure udp6-1400-20k 6 udp 1400 1 forward 20000 0 "$rep"
    done
}

a2_matrix() {
    local rep
    for rep in 1 2; do
        measure tcp4-f1-fwd 4 tcp 0 1 forward 0 0 "$rep"
        measure tcp6-f1-fwd 6 tcp 0 1 forward 0 0 "$rep"
        measure udp4-64-20k 4 udp 64 1 forward 20000 0 "$rep"
        measure udp4-1400-20k 4 udp 1400 1 forward 20000 0 "$rep"
        measure udp6-64-20k 6 udp 64 1 forward 20000 0 "$rep"
    done
}

sw_matrix() {
    local rep
    for rep in 1 2 3; do
        measure sw4-64-10k 4 sw 64 1 forward 10000 1 "$rep"
        measure sw4-64-20k 4 sw 64 1 forward 20000 1 "$rep"
        measure sw4-1400-20k 4 sw 1400 1 forward 20000 1 "$rep"
    done
}

build
printf 'case,state,family,proto,size,flows,direction,target_pps,sent,received,offered_pps,received_pps,offered_bps,received_bps,loss_pct,retransmits,mv7_rx,mv7_tx,eth1_rx,eth1_tx,sw65_rx,sw65_tx,itf0_rx_dropped,softnet_dropped,time_squeeze,cpu_agg,cpu0,cpu1,cpu2,cpu3,mem_available_kb,repeat,timestamp\n' >"$CSV"

run ip netns exec p7b iperf3 -s -p 5201 >"$OUTDIR/iperf-server.log" 2>&1 &
IPERF_PID=$!
trap 'kill "$IPERF_PID" 2>/dev/null || true' EXIT
sleep 1

case "$MODE" in
    tcp) tcp_matrix ;;
    udp) udp_matrix ;;
    sw) sw_matrix ;;
    b) b_matrix ;;
    a2) a2_matrix ;;
    all) tcp_matrix; udp_matrix; sw_matrix ;;
    *) printf 'usage: %s tcp|udp|sw|b|a2|all [outdir]\n' "$0" >&2; exit 2 ;;
esac
printf 'wrote %s\n' "$CSV"
