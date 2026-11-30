#!/bin/bash
# Phase VIII-A endpoint calibration with paced, sequence-numbered UDP.
#
# Usage:
#   ./calibrate-endpoint.sh veth   [outdir]   # host veth baseline; creates/removes namespaces
#   ./calibrate-endpoint.sh routed [outdir]   # requires p7a/p7b/vxres7 from topology.sh
#   ./calibrate-endpoint.sh fine   [outdir]   # 64 B knee, requires p7a/p7b
#   ./calibrate-endpoint.sh all    [outdir]   # veth + routed + fine
#
# The routed modes use the Phase VII research topology:
#   p7a 198.51.100.2 -> ER-X vxres7 -> p7b 203.0.113.2
# The ER-X HNAT offloads eligible UDP flows; the receiver is the host virtio
# endpoint. The veth baseline isolates the generator/receiver and host stack.
#
# Build: cc -O2 -Wall -Wextra -o seqgen seqgen.c
#        cc -O2 -Wall -Wextra -o seqrecv seqrecv.c

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
MODE=${1:-all}
OUTDIR=${2:-"$HERE/../evidence/endpoint"}
BIN=${BIN:-"$OUTDIR/bin"}
RAW=$OUTDIR/raw
mkdir -p "$BIN" "$RAW"

build() {
    cc -O2 -Wall -Wextra -o "$BIN/seqgen" "$HERE/seqgen.c" || exit 1
    cc -O2 -Wall -Wextra -o "$BIN/seqrecv" "$HERE/seqrecv.c" || exit 1
}

run() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo -n "$@"; fi
}

veth_up() {
    run ip netns del epcal-s 2>/dev/null || true
    run ip netns del epcal-r 2>/dev/null || true
    run ip link del epcal-vs 2>/dev/null || true
    run ip link del epcal-vr 2>/dev/null || true
    run ip netns add epcal-s
    run ip netns add epcal-r
    run ip link add epcal-vs type veth peer name epcal-vr
    run ip link set epcal-vs netns epcal-s
    run ip link set epcal-vr netns epcal-r
    run ip netns exec epcal-s ip link set lo up
    run ip netns exec epcal-r ip link set lo up
    run ip netns exec epcal-s ip link set epcal-vs up
    run ip netns exec epcal-r ip link set epcal-vr up
    run ip netns exec epcal-s ip addr add 192.0.2.10/24 dev epcal-vs
    run ip netns exec epcal-r ip addr add 192.0.2.11/24 dev epcal-vr
    run ip netns exec epcal-s ip neigh add 192.0.2.11 \
        lladdr "$(run ip netns exec epcal-r cat /sys/class/net/epcal-vr/address)" dev epcal-vs
    run ip netns exec epcal-r ip neigh add 192.0.2.10 \
        lladdr "$(run ip netns exec epcal-s cat /sys/class/net/epcal-vs/address)" dev epcal-vr
}

veth_down() {
    run ip netns del epcal-s 2>/dev/null || true
    run ip netns del epcal-r 2>/dev/null || true
    run ip link del epcal-vs 2>/dev/null || true
    run ip link del epcal-vr 2>/dev/null || true
}

case_one() {
    local sender_ns=$1 receiver_ns=$2 sender_addr=$3 receiver_addr=$4
    local size=$5 pps=$6 port=$7 csv=$8
    local rpid sent errs recv lost rpps loss
    run ip netns exec "$receiver_ns" "$BIN/seqrecv" -4 -p "$port" -t 7 -q >"$RAW/recv-$port.out" &
    rpid=$!
    sleep 0.3
    run ip netns exec "$sender_ns" "$BIN/seqgen" -4 -d "$receiver_addr" -p "$port" \
        -l "$size" -t 5 -r "$pps" >"$RAW/sent-$port.out"
    wait "$rpid" 2>/dev/null || true
    sent=$(sed -n 's/.*sent=\([0-9]*\).*/\1/p' "$RAW/sent-$port.out")
    errs=$(sed -n 's/.*errors=\([0-9]*\).*/\1/p' "$RAW/sent-$port.out")
    recv=$(sed -n 's/.*received=\([0-9]*\).*/\1/p' "$RAW/recv-$port.out")
    lost=$(sed -n 's/.*lost_total=\([0-9]*\).*/\1/p' "$RAW/recv-$port.out")
    rpps=$(sed -n 's/.*pps=\([0-9]*\).*/\1/p' "$RAW/recv-$port.out" | tail -1)
    if [ "${sent:-0}" -gt 0 ]; then
        loss=$(awk -v s="$sent" -v r="$recv" 'BEGIN{printf "%.2f", 100*(s-r)/s}')
    else
        loss=0
    fi
    printf '%s,%s,%s,%s,%s,%s,%s,%s\n' "$size" "$pps" "$sent" "$errs" "$recv" "$lost" "$rpps" "$loss" >>"$csv"
    printf '%s %s/%s pps sent=%s recv=%s recv_pps=%s loss=%s%%\n' \
        "$sender_addr" "$size" "$pps" "$sent" "$recv" "$rpps" "$loss"
}

veth_ramp() {
    local csv=$OUTDIR/veth-baseline.csv
    printf 'size,target_pps,sent,errors,received,lost_total,recv_pps,loss_pct\n' >"$csv"
    veth_up
    local port=18000
    for spec in "64 50000" "64 100000" "64 200000" "512 50000" "512 100000" "1400 50000" "1400 100000"; do
        read -r size pps <<<"$spec"
        port=$((port + 1))
        case_one epcal-s epcal-r 192.0.2.10 192.0.2.11 "$size" "$pps" "$port" "$csv"
    done
    veth_down
}

routed_ramp() {
    local csv=$OUTDIR/routed-ramp.csv
    printf 'size,target_pps,sent,errors,received,lost_total,recv_pps,loss_pct\n' >"$csv"
    local port=19000
    for spec in "64 20000" "64 40000" "64 58000" "512 20000" "512 40000" "512 58000" \
                "1400 10000" "1400 20000" "1400 30000" "1400 40000"; do
        read -r size pps <<<"$spec"
        port=$((port + 1))
        case_one p7a p7b 198.51.100.2 203.0.113.2 "$size" "$pps" "$port" "$csv"
    done
}

fine_ramp() {
    local csv=$OUTDIR/fine-ramp.csv
    printf 'size,target_pps,sent,errors,received,lost_total,recv_pps,loss_pct\n' >"$csv"
    local port=20000 pps
    for pps in 40000 42000 44000 46000 48000 50000 52000 54000 56000 58000; do
        port=$((port + 1))
        case_one p7a p7b 198.51.100.2 203.0.113.2 64 "$pps" "$port" "$csv"
    done
}

build
case "$MODE" in
    veth) veth_ramp ;;
    routed) routed_ramp ;;
    fine) fine_ramp ;;
    all) veth_ramp; routed_ramp; fine_ramp ;;
    *) printf 'usage: %s veth|routed|fine|all [outdir]\n' "$0" >&2; exit 2 ;;
esac
printf 'wrote %s\n' "$OUTDIR"
