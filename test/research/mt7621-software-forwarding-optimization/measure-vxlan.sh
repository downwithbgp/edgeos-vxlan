#!/bin/bash
# Compact Phase VIII-B static IPv6 VXLAN measurement.
#
# Requires the Phase VII topology and `vxlan-static.sh 6 up` (p7v, vxres7,
# VNI 5001, tenant 2001:db8:50::1/::2, ER-X tenant iperf3 server).
#
# Usage:
#   ERX_HOST=ubnt@<router> ./measure-vxlan.sh <label> tcp <flows> 0 0 <forward|reverse> [outdir]
#   ERX_HOST=ubnt@<router> ./measure-vxlan.sh <label> udp <flows> <size> <rate> <forward|reverse> [outdir]
#   ERX_HOST=ubnt@<router> ./measure-vxlan.sh <label> ping <flows> <size> <rate> <forward|reverse> [outdir]
#
# The script records the ER-X vxe7/mv7/tn7/eth1 counter deltas, the 1 Hz
# monitor summary (per-CPU, IRQ, NET_RX softirq, memory) and the iperf3 JSON.
# It makes no runtime tuning change; candidate application is separate.

set -u

ERX_HOST=${ERX_HOST:-}
LABEL=${1:-}
PROTO=${2:-tcp}
FLOWS=${3:-1}
SIZE=${4:-0}
RATE=${5:-0}
DIR=${6:-forward}
OUT=${7:-./evidence}
HERE=$(cd "$(dirname "$0")" && pwd)
MON=$HERE/../mt7621-performance/monitor.sh
SUM=$HERE/../mt7621-performance/summarize-monitor.py
TENANT=2001:db8:50::2

die() { printf '%s\n' "$*" >&2; exit 1; }
[ -n "$ERX_HOST" ] || die "ERX_HOST is required"
[ -n "$LABEL" ] || die "label is required"
case "$LABEL" in *[!A-Za-z0-9_.-]*) die "unsafe label" ;; esac
case "$PROTO" in tcp|udp|ping) ;; *) die "proto must be tcp, udp or ping" ;; esac
case "$DIR" in forward|reverse) ;; *) die "direction must be forward or reverse" ;; esac

run() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo -n "$@"; fi
}
erx_counters() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR "$ERX_HOST" \
        'sudo -n bash -s' <<'EOS'
ip netns exec vxres7 cat /sys/class/net/vxe7/statistics/rx_packets
ip netns exec vxres7 cat /sys/class/net/vxe7/statistics/tx_packets
ip netns exec vxres7 cat /sys/class/net/mv7/statistics/rx_packets
ip netns exec vxres7 cat /sys/class/net/mv7/statistics/tx_packets
ip netns exec vxres7 cat /sys/class/net/tn7/statistics/rx_packets
ip netns exec vxres7 cat /sys/class/net/tn7/statistics/tx_packets
cat /sys/class/net/eth1/statistics/rx_packets
cat /sys/class/net/eth1/statistics/tx_packets
EOS
}
summary_key() {
    local key=$1 file=$2
    sed -n "s/^${key}=//p" "$file" | tail -1
}
net_rx_delta() {
    local cpu=$1
    awk -v c="$cpu" '
        /NET_RX:/ { v=$(2 + c); if (first == "") first = v; last = v }
        END { if (first != "") print last - first; else print "na" }' "$MONLOG"
}

mkdir -p "$OUT"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
JSON=$OUT/$LABEL-$STAMP.json
MONLOG=$OUT/$LABEL-$STAMP.monitor.txt
SUMMARY=$OUT/$LABEL-$STAMP.summary.txt
PING=$OUT/$LABEL-$STAMP.ping.txt
CSV=$OUT/results.csv

if [ ! -s "$CSV" ]; then
    printf '%s\n' "label,proto,flows,size,rate,direction,offered_bps,received_bps,lost_pct,remote_cpu_pct,vxe7_rx,vxe7_tx,mv7_rx,mv7_tx,tn7_rx,tn7_tx,eth1_rx,eth1_tx,cpu_all,cpu0,cpu1,cpu2,cpu3,eth_irq_delta,net_rx0,net_rx1,net_rx2,net_rx3,mem_min_kb,rc,timestamp" >"$CSV"
fi

BEFORE=$(erx_counters) || die "cannot read ER-X counters"
ERX_HOST="$ERX_HOST" "$MON" start >/dev/null 2>&1 || true
sleep 1

RC=0
if [ "$PROTO" = ping ]; then
    run timeout 30 ip netns exec p7v iperf3 -c "$TENANT" -t 12 --json >"$JSON" 2>"$OUT/$LABEL-$STAMP.err" &
    IPERF_PID=$!
    sleep 2
    run timeout 30 ip netns exec p7v ping -6 -c 50 -i 0.1 "$TENANT" >"$PING" 2>&1 || RC=$?
    wait "$IPERF_PID" 2>/dev/null || true
    OFFERED=0
    RECEIVED=0
    LOST=$(sed -n 's/.* \([0-9]*\)% packet loss.*/\1/p' "$PING" | tail -1)
    RTT=$(sed -n 's/.*rtt min\/avg\/max\/mdev = //p' "$PING" | tail -1)
    printf 'ping rtt=%s loss=%s%%\n' "$RTT" "${LOST:-na}" >>"$PING"
else
    ARGS=(-c "$TENANT" -t 10 --json)
    if [ "$PROTO" = tcp ]; then
        [ "$FLOWS" -gt 1 ] && ARGS+=(-P "$FLOWS")
        [ "$DIR" = reverse ] && ARGS+=(-R)
    else
        ARGS=(-u -c "$TENANT" -t 10 --json -l "$SIZE" -b "$RATE")
        [ "$FLOWS" -gt 1 ] && ARGS+=(-P "$FLOWS")
        [ "$DIR" = reverse ] && ARGS+=(-R)
    fi
    run timeout 30 ip netns exec p7v iperf3 "${ARGS[@]}" >"$JSON" 2>"$OUT/$LABEL-$STAMP.err"
    RC=$?
    OFFERED=$(jq -r '.end.sum_sent.bits_per_second // 0' "$JSON" 2>/dev/null || printf '0')
    RECEIVED=$(jq -r '.end.sum_received.bits_per_second // .end.sum.bits_per_second // 0' "$JSON" 2>/dev/null || printf '0')
    LOST=$(jq -r '.end.sum.lost_percent // "na"' "$JSON" 2>/dev/null || printf 'na')
    RTT=$(jq -r '.end.cpu_utilization_percent.remote_total // "na"' "$JSON" 2>/dev/null || printf 'na')
fi

ERX_HOST="$ERX_HOST" "$MON" stop >/dev/null 2>&1 || true
ERX_HOST="$ERX_HOST" "$MON" fetch >"$MONLOG" 2>/dev/null || true
python3 "$SUM" "$MONLOG" >"$SUMMARY" 2>/dev/null || true
AFTER=$(erx_counters) || true

delta() {
    local n=$1
    local b a
    b=$(printf '%s\n' "$BEFORE" | sed -n "${n}p")
    a=$(printf '%s\n' "$AFTER" | sed -n "${n}p")
    printf '%s' "$(( ${a:-0} - ${b:-0} ))"
}
CPU_ALL=$(summary_key cpu_busy_pct "$SUMMARY")
CPU0=$(summary_key cpu0_busy_pct "$SUMMARY")
CPU1=$(summary_key cpu1_busy_pct "$SUMMARY")
CPU2=$(summary_key cpu2_busy_pct "$SUMMARY")
CPU3=$(summary_key cpu3_busy_pct "$SUMMARY")
IRQ=$(summary_key eth_irq_delta "$SUMMARY")
NR0=$(net_rx_delta 0)
NR1=$(net_rx_delta 1)
NR2=$(net_rx_delta 2)
NR3=$(net_rx_delta 3)
MEM=$(summary_key mem_available_min_kb "$SUMMARY")

printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
    "$LABEL" "$PROTO" "$FLOWS" "$SIZE" "$RATE" "$DIR" "$OFFERED" "$RECEIVED" "$LOST" "$RTT" \
    "$(delta 1)" "$(delta 2)" "$(delta 3)" "$(delta 4)" "$(delta 5)" "$(delta 6)" \
    "$(delta 7)" "$(delta 8)" "${CPU_ALL:-na}" "${CPU0:-na}" "${CPU1:-na}" "${CPU2:-na}" \
    "${CPU3:-na}" "${IRQ:-na}" "${NR0:-na}" "${NR1:-na}" "${NR2:-na}" "${NR3:-na}" \
    "${MEM:-na}" "$RC" "$STAMP" >>"$CSV"

printf '%s proto=%s flows=%s size=%s rate=%s dir=%s offered=%s received=%s loss=%s rtt=%s cpu=%s/%s/%s/%s vxe7=%s/%s tn7=%s/%s eth1=%s/%s rc=%s\n' \
    "$LABEL" "$PROTO" "$FLOWS" "$SIZE" "$RATE" "$DIR" "$OFFERED" "$RECEIVED" "$LOST" "$RTT" \
    "${CPU_ALL:-na}" "${CPU0:-na}" "${CPU1:-na}" "${CPU2:-na}" \
    "$(delta 1)" "$(delta 2)" "$(delta 5)" "$(delta 6)" "$(delta 7)" "$(delta 8)" "$RC"
[ "$RC" -eq 0 ]
