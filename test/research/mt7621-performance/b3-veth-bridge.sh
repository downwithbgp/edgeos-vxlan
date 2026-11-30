#!/bin/bash
# Phase VII-B B3: veth-only Linux software bridge baseline.
# The mv7 macvlan bridge port is blocked (see p03-bridge.sh); this tests the
# bridge itself with two veth pairs and two ER-X namespaces.
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
DIR=/home/vadim/edgeos-vxlan/test/research/mt7621-performance
OUT=/tmp/reasonix-session-tmp-2361372741/b3-veth
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
erx() { $SSH "sudo -n bash -c '$*'"; }
mkdir -p "$OUT"

erx 'ip netns exec vxres7c pkill -x iperf3 2>/dev/null || true; ip netns del vxres7b 2>/dev/null || true; ip netns del vxres7c 2>/dev/null || true; ip netns exec vxres7 ip link del br7 2>/dev/null || true; ip netns exec vxres7 ip link del vethA 2>/dev/null || true; ip netns exec vxres7 ip link del vethC 2>/dev/null || true; ip netns exec vxres7 ip link add br7 type bridge; ip netns exec vxres7 ip link set br7 up; ip netns exec vxres7 ip link set br7 type bridge stp_state 0 forward_delay 0 vlan_filtering 0; ip netns exec vxres7 ip link add vethA type veth peer name vethB; ip netns exec vxres7 ip link add vethC type veth peer name vethD; ip netns exec vxres7 ip link set vethA master br7; ip netns exec vxres7 ip link set vethC master br7; ip netns exec vxres7 ip link set vethA up; ip netns exec vxres7 ip link set vethC up; ip netns add vxres7b; ip netns add vxres7c; ip netns exec vxres7 ip link set vethB netns vxres7b; ip netns exec vxres7 ip link set vethD netns vxres7c; ip netns exec vxres7b ip link set lo up; ip netns exec vxres7b ip link set vethB up; ip netns exec vxres7b ip addr add 198.51.100.50/24 dev vethB; ip netns exec vxres7b sysctl -w net.ipv4.conf.all.rp_filter=0 >/dev/null; ip netns exec vxres7c ip link set lo up; ip netns exec vxres7c ip link set vethD up; ip netns exec vxres7c ip addr add 198.51.100.51/24 dev vethD; ip netns exec vxres7c sysctl -w net.ipv4.conf.all.rp_filter=0 >/dev/null'

erx 'ip netns exec vxres7b ping -c 3 -W 1 198.51.100.51' > "$OUT/ping.raw" 2>&1 || true
grep -E 'packet loss|transmitted' "$OUT/ping.raw" > "$OUT/ping.txt" || true
erx 'ip netns exec vxres7c pkill -x iperf3 2>/dev/null || true; ip netns exec vxres7c iperf3 -s -B 198.51.100.51 -D --logfile /tmp/b3-veth-iperf.log'

counters() {
  # shellcheck disable=SC2016
  erx 'for d in br7 vethA vethC; do echo == $d; ip netns exec vxres7 cat /sys/class/net/$d/statistics/rx_packets /sys/class/net/$d/statistics/tx_packets; done; echo == vethB; ip netns exec vxres7b cat /sys/class/net/vethB/statistics/rx_packets /sys/class/net/vethB/statistics/tx_packets; echo == vethD; ip netns exec vxres7c cat /sys/class/net/vethD/statistics/rx_packets /sys/class/net/vethD/statistics/tx_packets' 2>/dev/null
}

ERX_HOST=$ERX "$DIR/monitor.sh" start >/dev/null
run_case() {
  local case=$1; shift
  counters > "$OUT/$case-before.txt"
  erx "ip netns exec vxres7b iperf3 -c 198.51.100.51 $* --json" > "$OUT/$case.raw" 2>&1
  sed -n '/^{/,$p' "$OUT/$case.raw" > "$OUT/$case.json"
  counters > "$OUT/$case-after.txt"
}
run_case tcp1 -t 10
run_case udp1400 -t 10 -u -b 50M -l 1400
run_case udp64 -t 10 -u -b 50M -l 64

ERX_HOST=$ERX "$DIR/monitor.sh" stop >/dev/null 2>&1
ERX_HOST=$ERX "$DIR/monitor.sh" fetch > "$OUT/erx-monitor.txt" 2>/dev/null
erx 'ip netns exec vxres7c pkill -x iperf3 2>/dev/null || true; ip netns del vxres7b 2>/dev/null || true; ip netns del vxres7c 2>/dev/null || true; ip netns exec vxres7 ip link del br7 2>/dev/null || true; ip netns exec vxres7 ip link del vethA 2>/dev/null || true; ip netns exec vxres7 ip link del vethC 2>/dev/null || true'
echo "veth bridge baseline done: $OUT"
