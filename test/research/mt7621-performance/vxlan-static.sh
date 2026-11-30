#!/bin/bash
# Phase VII static VXLAN V01/V02/V03 research helper.
#
# Topology:
#   host p7v (reference VTEP) -- underlay macvlan -- ER-X vxres7 (research VTEP)
#   tenant tnv7p .1 <-> VNI 5001 <-> tenant tn7p .2
#
# Usage:
#   sudo ERX_HOST=ubnt@<router> HOST_IF=<host-nic> ./vxlan-static.sh <6|4> up
#   sudo ERX_HOST=ubnt@<router> ./vxlan-static.sh <6|4> measure
#   sudo ERX_HOST=ubnt@<router> HOST_IF=<host-nic> ./vxlan-static.sh <6|4> down
#
# Underlay 6 = V02/V03 IPv6 (MTU 1430); underlay 4 = V01 IPv4 (MTU 1450).
# The ER-X tenant is a local veth endpoint, so the ER-X's userspace iperf3
# endpoint cost is part of every result; the direct no-VXLAN baseline uses the
# same ER-X mv7 endpoint on the underlay-family address. This is a research
# helper, not product code.

set -u
ERX_HOST=${ERX_HOST:-}
HOST_IF=${HOST_IF:-}
UNDERLAY=${1:-6}
ACTION=${2:-up}
OUT=${OUTDIR:-./evidence}
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CSV="$OUT/vxlan-static.csv"

case "$UNDERLAY" in
    6) E_UNDER=2001:db8:7a::1; H_UNDER=2001:db8:7a::12; MTU=1430 ;;
    4) E_UNDER=198.51.100.1; H_UNDER=198.51.100.12; MTU=1450 ;;
    *) printf 'underlay must be 6 or 4\n' >&2; exit 2 ;;
esac

die() { printf '%s\n' "$*" >&2; exit 1; }
[ -n "$ERX_HOST" ] || die "ERX_HOST is required"

run() {
    if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo -n "$@"; fi
}

erx() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" "sudo -n bash -c '$*'"; }
erx_script() { ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n bash -s'; }

up() {
    [ -n "$HOST_IF" ] || die "HOST_IF is required for up"

    erx_script <<EOF || die "ER-X VXLAN setup failed"
set -e
ip netns exec vxres7 ip link del vxe7 2>/dev/null || true
ip netns exec vxres7 ip link del brv7 2>/dev/null || true
ip netns exec vxres7 ip link del tn7 2>/dev/null || true
ip netns exec vxres7 ip link add vxe7 type vxlan id 5001 dev mv7 local $E_UNDER remote $H_UNDER dstport 4789 nolearning
ip netns exec vxres7 ip link set vxe7 mtu $MTU
ip netns exec vxres7 ip link add brv7 type bridge
ip netns exec vxres7 ip link set brv7 mtu $MTU
ip netns exec vxres7 ip link set brv7 up
ip netns exec vxres7 ip link set vxe7 master brv7
ip netns exec vxres7 ip link set vxe7 up
ip netns exec vxres7 ip link add tn7 type veth peer name tn7p
ip netns exec vxres7 ip link set tn7 master brv7
ip netns exec vxres7 ip link set tn7 mtu $MTU
ip netns exec vxres7 ip link set tn7 up
ip netns exec vxres7 ip link set tn7p mtu $MTU
ip netns exec vxres7 ip link set tn7p up
ip netns exec vxres7 ip addr add 2001:db8:50::2/64 dev tn7p nodad
EOF

    run ip netns del p7v 2>/dev/null || true
    run ip link del mvv7 2>/dev/null || true
    run ip netns add p7v
    run ip link add link "$HOST_IF" name mvv7 type macvlan mode bridge
    run ip link set mvv7 netns p7v
    run ip netns exec p7v ip link set lo up
    run ip netns exec p7v ip link set mvv7 up
    if [ "$UNDERLAY" = 6 ]; then
        run ip netns exec p7v ip -6 addr add "$H_UNDER/128" dev mvv7 nodad
        run ip netns exec p7v ip -6 route add "$E_UNDER/128" dev mvv7
    else
        run ip netns exec p7v ip addr add "$H_UNDER/32" dev mvv7
        run ip netns exec p7v ip route add "$E_UNDER/32" dev mvv7
    fi
    run ip netns exec p7v ip link add vxv7 type vxlan id 5001 dev mvv7 local "$H_UNDER" remote "$E_UNDER" dstport 4789 nolearning
    run ip netns exec p7v ip link set vxv7 mtu "$MTU"
    run ip netns exec p7v ip link add brv7h type bridge
    run ip netns exec p7v ip link set brv7h mtu "$MTU"
    run ip netns exec p7v ip link set brv7h up
    run ip netns exec p7v ip link set vxv7 master brv7h
    run ip netns exec p7v ip link set vxv7 up
    run ip netns exec p7v ip link add tnv7 type veth peer name tnv7p
    run ip netns exec p7v ip link set tnv7 master brv7h
    run ip netns exec p7v ip link set tnv7 mtu "$MTU"
    run ip netns exec p7v ip link set tnv7 up
    run ip netns exec p7v ip link set tnv7p mtu "$MTU"
    run ip netns exec p7v ip link set tnv7p up
    run ip netns exec p7v ip addr add 2001:db8:50::1/64 dev tnv7p nodad

    H_MAC=$(run ip netns exec p7v cat /sys/class/net/tnv7p/address)
    E_MAC=$(erx 'ip netns exec vxres7 cat /sys/class/net/tn7p/address')
    erx "ip netns exec vxres7 bridge fdb add $H_MAC dev vxe7 dst $H_UNDER"
    run ip netns exec p7v bridge fdb add "$E_MAC" dev vxv7 dst "$E_UNDER"

    erx 'ip netns exec vxres7 pkill -x iperf3 2>/dev/null || true'
    erx 'ip netns exec vxres7 iperf3 -s -B 2001:db8:50::2 -D --logfile /tmp/vxres7-tn-iperf.log'

    printf '%s\n' "=== VXLAN tenant ping ==="
    run ip netns exec p7v ping -6 -c 3 -W 1 2001:db8:50::2 2>&1 | tail -3
    printf '%s\n' "=== static FDB ==="
    erx 'ip netns exec vxres7 bridge fdb show dev vxe7 | grep -v permanent | head -8'
    run ip netns exec p7v bridge fdb show dev vxv7 2>/dev/null | grep -v permanent | head -8
}

vx_counters() {
    erx "ip netns exec vxres7 cat /sys/class/net/vxe7/statistics/rx_packets; ip netns exec vxres7 cat /sys/class/net/vxe7/statistics/tx_packets; ip netns exec vxres7 cat /sys/class/net/mv7/statistics/rx_packets; ip netns exec vxres7 cat /sys/class/net/mv7/statistics/tx_packets; ip netns exec vxres7 cat /sys/class/net/tn7/statistics/rx_packets; ip netns exec vxres7 cat /sys/class/net/tn7/statistics/tx_packets; cat /sys/class/net/eth1/statistics/rx_packets; cat /sys/class/net/eth1/statistics/tx_packets"
}

run_vx() {
    local case=$1 proto=$2 size=$3 flows=$4 rate=$5
    local stamp json before after
    stamp=$(date -u +%Y%m%dT%H%M%SZ)
    json="$OUT/$case-$stamp.json"
    before=$(vx_counters)
    ERX_HOST="$ERX_HOST" "$SCRIPT_DIR/monitor.sh" start >/dev/null 2>&1
    sleep 1
    local args=(-c 2001:db8:50::2 -t 10 -P "$flows" --json)
    if [ "$proto" = udp ]; then args=(-u "${args[@]}" -l "$size" -b "$rate"); fi
    run timeout 60 ip netns exec p7v iperf3 "${args[@]}" > "$json" 2>"$OUT/$case-$stamp.err"
    local rc=$?
    ERX_HOST="$ERX_HOST" "$SCRIPT_DIR/monitor.sh" stop >/dev/null 2>&1
    ERX_HOST="$ERX_HOST" "$SCRIPT_DIR/monitor.sh" fetch > "$OUT/$case-$stamp.monitor.txt" 2>/dev/null
    after=$(vx_counters)
    local br ar
    br=$(printf '%s\n' "$before")
    ar=$(printf '%s\n' "$after")
    local vals=() i
    for i in 1 2 3 4 5 6 7 8; do
        local b a
        b=$(printf '%s\n' "$br" | sed -n "${i}p")
        a=$(printf '%s\n' "$ar" | sed -n "${i}p")
        vals+=($(( ${a:-0} - ${b:-0} )))
    done
    local offered received lost hostcpu remotecpu erx_cpu mem
    offered=$(jq -r '.end.sum_sent.bits_per_second // 0' "$json" 2>/dev/null || printf '0')
    received=$(jq -r '.end.sum_received.bits_per_second // .end.sum.bits_per_second // 0' "$json" 2>/dev/null || printf '0')
    lost=$(jq -r '.end.sum.lost_percent // "na"' "$json" 2>/dev/null || printf 'na')
    hostcpu=$(jq -r '.end.cpu_utilization_percent.host_total // "na"' "$json" 2>/dev/null || printf 'na')
    remotecpu=$(jq -r '.end.cpu_utilization_percent.remote_total // "na"' "$json" 2>/dev/null || printf 'na')
    local summary
    summary=$(python3 "$SCRIPT_DIR/summarize-monitor.py" "$OUT/$case-$stamp.monitor.txt" 2>/dev/null || true)
    erx_cpu=$(printf '%s\n' "$summary" | sed -n 's/^cpu_busy_pct=//p')
    mem=$(printf '%s\n' "$summary" | sed -n 's/^mem_available_min_kb=//p')
    if [ ! -s "$CSV" ]; then
        printf '%s\n' "case,underlay,proto,size,flows,rate,offered_bps,received_bps,lost_pct,host_cpu_pct,remote_cpu_pct,vxe7_rx,vxe7_tx,mv7_rx,mv7_tx,tn7_rx,tn7_tx,eth1_rx,eth1_tx,erx_cpu_pct,mem_min_kb,json,monitor,timestamp" > "$CSV"
    fi
    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
        "$case" "$UNDERLAY" "$proto" "$size" "$flows" "$rate" "$offered" "$received" "$lost" \
        "$hostcpu" "$remotecpu" "${vals[0]}" "${vals[1]}" "${vals[2]}" "${vals[3]}" \
        "${vals[4]}" "${vals[5]}" "${vals[6]}" "${vals[7]}" "${erx_cpu:-na}" "${mem:-na}" \
        "$json" "$OUT/$case-$stamp.monitor.txt" "$stamp" >> "$CSV"
    printf '%s rc=%s offered=%s received=%s lost=%s vxe7=%s/%s mv7=%s/%s tn7=%s/%s eth1=%s/%s cpu=%s\n' \
        "$case" "$rc" "$offered" "$received" "$lost" "${vals[0]}" "${vals[1]}" "${vals[2]}" "${vals[3]}" \
        "${vals[4]}" "${vals[5]}" "${vals[6]}" "${vals[7]}" "${erx_cpu:-na}"
}

measure() {
    mkdir -p "$OUT"
    # The direct no-VXLAN baseline uses the ER-X mv7 endpoint and host p7a.
    # Use the underlay family's address and family; the earlier helper hard-coded
    # the IPv6 endpoint and produced invalid "IPv4" baseline rows (see
    # evidence/corrections/README.md).
    erx 'ip netns exec vxres7 pkill -x iperf3 2>/dev/null || true'
    erx "ip netns exec vxres7 iperf3 -s -B $E_UNDER -D --logfile /tmp/vxres7-mv-iperf.log"
    ERX_HOST="$ERX_HOST" OUTDIR="$OUT" "$SCRIPT_DIR/measure.sh" "BASELINE-${UNDERLAY}-tcp1" vxres7 "$UNDERLAY" tcp 0 10 1 0 forward
    ERX_HOST="$ERX_HOST" OUTDIR="$OUT" "$SCRIPT_DIR/measure.sh" "BASELINE-${UNDERLAY}-udp64-50m" vxres7 "$UNDERLAY" udp 64 10 1 50M forward
    if [ "$UNDERLAY" = 6 ]; then
        ERX_HOST="$ERX_HOST" OUTDIR="$OUT" "$SCRIPT_DIR/measure.sh" "BASELINE-${UNDERLAY}-udp1382-50m" vxres7 "$UNDERLAY" udp 1382 10 1 50M forward
    else
        ERX_HOST="$ERX_HOST" OUTDIR="$OUT" "$SCRIPT_DIR/measure.sh" "BASELINE-${UNDERLAY}-udp1402-50m" vxres7 "$UNDERLAY" udp 1402 10 1 50M forward
    fi

    # Restore the ER-X tenant VXLAN server for the VXLAN cases.
    erx 'ip netns exec vxres7 pkill -x iperf3 2>/dev/null || true'
    erx 'ip netns exec vxres7 iperf3 -s -B 2001:db8:50::2 -D --logfile /tmp/vxres7-tn-iperf.log'
    run_vx "V0${UNDERLAY}-tcp1" tcp 0 1 0
    run_vx "V0${UNDERLAY}-udp64-50m" udp 64 1 50M
    if [ "$UNDERLAY" = 6 ]; then
        run_vx "V0${UNDERLAY}-udp1382-50m" udp 1382 1 50M
    else
        run_vx "V0${UNDERLAY}-udp1402-50m" udp 1402 1 50M
    fi
}

down() {
    erx_script <<'EOF'
set -u
ip netns exec vxres7 ip link del vxe7 2>/dev/null || true
ip netns exec vxres7 ip link del brv7 2>/dev/null || true
ip netns exec vxres7 ip link del tn7 2>/dev/null || true
ip netns exec vxres7 pkill -x iperf3 2>/dev/null || true
EOF
    run ip netns exec p7v pkill -x iperf3 2>/dev/null || true
    run ip netns del p7v 2>/dev/null || true
    run ip link del mvv7 2>/dev/null || true
    ERX_HOST="$ERX_HOST" "$SCRIPT_DIR/monitor.sh" stop >/dev/null 2>&1 || true
}

case "$ACTION" in
    up) up ;;
    measure) measure ;;
    down) down ;;
    *) die "usage: ERX_HOST=... HOST_IF=... $0 <6|4> up|measure|down" ;;
esac
