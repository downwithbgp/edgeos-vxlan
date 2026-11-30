#!/bin/bash
# Run one Phase VII measurement case and append a structured row.
#
# Usage:
#   sudo ERX_HOST=ubnt@<router> ./measure.sh \
#       <case> <target> <family> <proto> <size> <duration> <flows> <rate> <direction>
#
#   target     p7b (transit through the ER-X) or vxres7 (ER-X endpoint diagnostic)
#   family     4 or 6
#   proto      tcp or udp
#   size       UDP payload bytes; TCP block size (0 = iperf3 default)
#   duration   seconds
#   flows      parallel streams
#   rate       UDP offered rate (e.g. 500M) or 0 for unlimited; TCP rate limit if non-zero
#   direction  forward or reverse (client -> server or server -> client)
#
# The iperf3 server must already be running in the target namespace. The script
# starts the ER-X sampler, records counter deltas, saves the JSON and monitor log,
# and appends a row to $OUTDIR/results.csv.
#
# Environment:
#   ERX_HOST   SSH target for the ER-X (required)
#   ERX_PORT   ER-X physical port carrying the host link (default eth1)
#   ERX_NETNS  ER-X research namespace (default vxres7)
#   ERX_MV     ER-X research macvlan (default mv7)
#   OUTDIR     evidence directory (default ./evidence)

set -u

ERX_HOST=${ERX_HOST:-}
ERX_PORT=${ERX_PORT:-eth1}
ERX_NETNS=${ERX_NETNS:-vxres7}
ERX_MV=${ERX_MV:-mv7}
OUTDIR=${OUTDIR:-./evidence}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

CASE=${1:-}
TARGET=${2:-}
FAMILY=${3:-}
PROTO=${4:-}
SIZE=${5:-}
DURATION=${6:-}
FLOWS=${7:-}
RATE=${8:-}
DIRECTION=${9:-}

die() { printf '%s\n' "$*" >&2; exit 1; }

[ -n "$ERX_HOST" ] || die "ERX_HOST is required"
[ -n "$CASE" ] || die "case is required"
case "$TARGET" in p7b|vxres7) ;; *) die "target must be p7b or vxres7" ;; esac
case "$FAMILY" in 4|6) ;; *) die "family must be 4 or 6" ;; esac
case "$PROTO" in tcp|udp) ;; *) die "proto must be tcp or udp" ;; esac
case "$DIRECTION" in forward|reverse) ;; *) die "direction must be forward or reverse" ;; esac
case "$CASE" in *[!A-Za-z0-9_.-]*) die "case name contains unsupported characters" ;; esac
case "$DURATION$FLOWS" in *[!0-9]*) die "duration and flows must be numeric" ;; esac
[ "$DURATION" -gt 0 ] || die "duration must be positive"
[ "$FLOWS" -gt 0 ] || die "flows must be positive"
command -v jq >/dev/null 2>&1 || die "jq is required"

if [ "$TARGET" = p7b ]; then
    if [ "$FAMILY" = 4 ]; then ADDR=203.0.113.2; else ADDR=2001:db8:7b::2; fi
else
    if [ "$FAMILY" = 4 ]; then ADDR=198.51.100.1; else ADDR=2001:db8:7a::1; fi
fi

run() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo -n "$@"
    fi
}

run ip netns list 2>/dev/null | grep -q '^p7a' || die "host namespace p7a is missing; run topology.sh up"

erx_mv7() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n bash -c 'ip netns exec $ERX_NETNS cat /sys/class/net/$ERX_MV/statistics/rx_packets; ip netns exec $ERX_NETNS cat /sys/class/net/$ERX_MV/statistics/tx_packets'" 2>/dev/null
}

erx_port() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n bash -c 'cat /sys/class/net/$ERX_PORT/statistics/rx_packets; cat /sys/class/net/$ERX_PORT/statistics/tx_packets'" 2>/dev/null
}

mkdir -p "$OUTDIR"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
JSON="$OUTDIR/$CASE-$STAMP.json"
MONLOG="$OUTDIR/$CASE-$STAMP.monitor.txt"
CSV="$OUTDIR/results.csv"

mv7_before=$(erx_mv7) || die "cannot read $ERX_MV counters"
port_before=$(erx_port) || die "cannot read $ERX_PORT counters"
mv7_rx_before=$(printf '%s\n' "$mv7_before" | sed -n '1p')
mv7_tx_before=$(printf '%s\n' "$mv7_before" | sed -n '2p')
port_rx_before=$(printf '%s\n' "$port_before" | sed -n '1p')
port_tx_before=$(printf '%s\n' "$port_before" | sed -n '2p')

ERX_HOST="$ERX_HOST" "$SCRIPT_DIR/monitor.sh" start >/dev/null || die "monitor start failed"
sleep 1

args=(-c "$ADDR" -t "$DURATION" -P "$FLOWS" --json)
if [ "$FAMILY" = 6 ]; then args=(-6 "${args[@]}"); fi
if [ "$PROTO" = udp ]; then
    args=(-u "${args[@]}" -l "$SIZE" -b "$RATE")
elif [ "$SIZE" != 0 ]; then
    args+=(-l "$SIZE")
fi
if [ "$PROTO" = tcp ] && [ "$RATE" != 0 ]; then args+=(-b "$RATE"); fi
if [ "$DIRECTION" = reverse ]; then args+=(-R); fi

run timeout 60 ip netns exec p7a iperf3 "${args[@]}" > "$JSON" 2>"$OUTDIR/$CASE-$STAMP.err"
RC=$?
ERX_HOST="$ERX_HOST" "$SCRIPT_DIR/monitor.sh" stop >/dev/null 2>&1 || true
ERX_HOST="$ERX_HOST" "$SCRIPT_DIR/monitor.sh" fetch > "$MONLOG" 2>/dev/null || true

mv7_after=$(erx_mv7) || true
port_after=$(erx_port) || true
mv7_rx_after=$(printf '%s\n' "$mv7_after" | sed -n '1p')
mv7_tx_after=$(printf '%s\n' "$mv7_after" | sed -n '2p')
port_rx_after=$(printf '%s\n' "$port_after" | sed -n '1p')
port_tx_after=$(printf '%s\n' "$port_after" | sed -n '2p')

mv7_rx_delta=$(( ${mv7_rx_after:-0} - ${mv7_rx_before:-0} ))
mv7_tx_delta=$(( ${mv7_tx_after:-0} - ${mv7_tx_before:-0} ))
port_rx_delta=$(( ${port_rx_after:-0} - ${port_rx_before:-0} ))
port_tx_delta=$(( ${port_tx_after:-0} - ${port_tx_before:-0} ))

offered=$(jq -r '.end.sum_sent.bits_per_second // 0' "$JSON" 2>/dev/null || printf '0')
received=$(jq -r '.end.sum_received.bits_per_second // .end.sum.bits_per_second // 0' "$JSON" 2>/dev/null || printf '0')
lost=$(jq -r '.end.sum.lost_percent // "na"' "$JSON" 2>/dev/null || printf 'na')
jitter=$(jq -r '.end.sum.jitter_ms // "na"' "$JSON" 2>/dev/null || printf 'na')
hostcpu=$(jq -r '.end.cpu_utilization_percent.host_total // "na"' "$JSON" 2>/dev/null || printf 'na')
remotecpu=$(jq -r '.end.cpu_utilization_percent.remote_total // "na"' "$JSON" 2>/dev/null || printf 'na')

summary=$(python3 "$SCRIPT_DIR/summarize-monitor.py" "$MONLOG" 2>/dev/null || true)
erx_cpu=$(printf '%s\n' "$summary" | sed -n 's/^cpu_busy_pct=//p')
erx_cpu0=$(printf '%s\n' "$summary" | sed -n 's/^cpu0_busy_pct=//p')
erx_mem=$(printf '%s\n' "$summary" | sed -n 's/^mem_available_min_kb=//p')
erx_cpu=${erx_cpu:-na}
erx_cpu0=${erx_cpu0:-na}
erx_mem=${erx_mem:-na}

if [ ! -s "$CSV" ]; then
    printf '%s\n' "case,target,family,proto,size,duration_s,flows,rate,direction,offered_bps,received_bps,lost_pct,jitter_ms,host_cpu_pct,remote_cpu_pct,mv7_rx_delta,mv7_tx_delta,erx_port_rx_delta,erx_port_tx_delta,erx_cpu_pct,erx_cpu0_pct,mem_available_min_kb,monitor_log,json,timestamp" > "$CSV"
fi
printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
    "$CASE" "$TARGET" "$FAMILY" "$PROTO" "$SIZE" "$DURATION" "$FLOWS" "$RATE" "$DIRECTION" \
    "$offered" "$received" "$lost" "$jitter" "$hostcpu" "$remotecpu" \
    "$mv7_rx_delta" "$mv7_tx_delta" "$port_rx_delta" "$port_tx_delta" \
    "$erx_cpu" "$erx_cpu0" "$erx_mem" \
    "$MONLOG" "$JSON" "$STAMP" >> "$CSV"

printf 'rc=%s offered_bps=%s received_bps=%s lost_pct=%s mv7_rx_delta=%s mv7_tx_delta=%s port_rx_delta=%s port_tx_delta=%s\n' \
    "$RC" "$offered" "$received" "$lost" "$mv7_rx_delta" "$mv7_tx_delta" "$port_rx_delta" "$port_tx_delta"
[ "$RC" -eq 0 ] || exit "$RC"
