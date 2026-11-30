#!/bin/bash
# Phase VII-B B3: P03 controlled bridge test.
# Hypothesis: the Phase VII-A P03 left 198.51.100.1/32 + route on the mv7
# macvlan bridge port, while br7 had no IP; move the address/route to br7.
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
OUT=/tmp/reasonix-session-tmp-2361372741/b3
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
erx() { $SSH "sudo -n bash -c '$*'"; }
mkdir -p "$OUT"

erx 'ip netns exec vxres7 ip -br addr; ip netns exec vxres7 ip route' > "$OUT/p03-before.txt"

erx 'ip netns exec vxres7 ip link del br7 2>/dev/null || true; ip netns exec vxres7 ip link del veth7 2>/dev/null || true; ip netns del vxres7b 2>/dev/null || true; ip netns exec vxres7 ip link add br7 type bridge; ip netns exec vxres7 ip link set br7 up; ip netns exec vxres7 ip link set br7 type bridge stp_state 0 forward_delay 0 vlan_filtering 0; ip netns exec vxres7 ip addr add 198.51.100.1/24 dev br7; ip netns exec vxres7 ip addr del 198.51.100.1/32 dev mv7; ip netns exec vxres7 ip route del 198.51.100.0/24 dev mv7; ip netns exec vxres7 ip link set mv7 master br7; ip netns exec vxres7 ip link add veth7 type veth peer name veth7p; ip netns exec vxres7 ip link set veth7 master br7; ip netns exec vxres7 ip link set veth7 up; ip netns add vxres7b; ip netns exec vxres7 ip link set veth7p netns vxres7b; ip netns exec vxres7b ip link set lo up; ip netns exec vxres7b ip link set veth7p up; ip netns exec vxres7b ip addr add 198.51.100.50/24 dev veth7p; ip netns exec vxres7b sysctl -w net.ipv4.conf.all.rp_filter=0 >/dev/null; ip netns exec vxres7b sysctl -w net.ipv4.conf.veth7p.rp_filter=0 >/dev/null'

erx 'ip netns exec vxres7 ip -br addr; ip netns exec vxres7 ip route; ip netns exec vxres7 bridge link; ip netns exec vxres7 bridge vlan; ip netns exec vxres7 bridge fdb; ip netns exec vxres7 ip -d link show br7; ip netns exec vxres7 ip -d link show mv7; ip netns exec vxres7 ip -d link show veth7; ip netns exec vxres7b ip -br addr; ip netns exec vxres7b ip route; ip netns exec vxres7b ip neigh' > "$OUT/p03-diag.txt"

sudo -n bash -c "ip netns exec p7a ping -c 5 -W 1 198.51.100.50 > '$OUT/p03-p7a-ping.txt' 2>&1"
sudo -n bash -c "ip netns exec p7a ip neigh > '$OUT/p03-p7a-neigh.txt' 2>&1"
erx 'ip netns exec vxres7b ping -c 3 -W 1 198.51.100.1' > "$OUT/p03-vb-ping.txt" 2>&1

# shellcheck disable=SC2016
erx 'for d in br7 mv7 veth7; do echo == $d; ip netns exec vxres7 cat /sys/class/net/$d/statistics/rx_packets /sys/class/net/$d/statistics/tx_packets; done; echo == veth7p; ip netns exec vxres7b cat /sys/class/net/veth7p/statistics/rx_packets /sys/class/net/veth7p/statistics/tx_packets' > "$OUT/p03-counters.txt"

erx 'ip netns exec vxres7 ip link del br7 2>/dev/null || true; ip netns exec vxres7 ip link del veth7 2>/dev/null || true; ip netns del vxres7b 2>/dev/null || true; ip netns exec vxres7 ip addr add 198.51.100.1/32 dev mv7; ip netns exec vxres7 ip route replace 198.51.100.0/24 dev mv7; ip netns exec vxres7 ip link set mv7 up; ip netns exec vxres7 ip -br addr; ip netns exec vxres7 ip route'
sudo -n bash -c "ip netns exec p7a ping -c 3 -W 1 203.0.113.2 > '$OUT/p03-p7b-ping.txt' 2>&1"

echo "P03 controlled test done: $OUT"
