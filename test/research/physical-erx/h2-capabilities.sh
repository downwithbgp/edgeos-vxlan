#!/bin/bash
# H2 capability probe: two isolated namespaces, IPv6 veth underlay,
# one VXLAN L2VNI, bridges and tenant veth endpoints. No production objects.
#
# Run as root on a lab host with iproute2, iputils-ping and (optionally)
# bridge-utils.  The topology is left in place at the end; rerun the script to
# delete and recreate it.  Only documentation addresses are used.
set -u

A=vxr5a
B=vxr5b
BRCTL=${BRCTL:-brctl}

cleanup() {
    ip netns del "$A" 2>/dev/null || true
    ip netns del "$B" 2>/dev/null || true
    ip link del ul5a 2>/dev/null || true
}

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

cleanup

ip netns add "$A" || fail "netns add $A"
ip netns add "$B" || fail "netns add $B"

# IPv6-only underlay between the two namespaces.
ip link add ul5a type veth peer name ul5b || fail "veth add"
ip link set ul5a netns "$A" || fail "move ul5a"
ip link set ul5b netns "$B" || fail "move ul5b"
ip netns exec "$A" ip link set lo up || fail "lo A"
ip netns exec "$B" ip link set lo up || fail "lo B"
ip netns exec "$A" ip -6 addr add 2001:db8:5::1/64 dev ul5a || fail "addr A"
ip netns exec "$B" ip -6 addr add 2001:db8:5::2/64 dev ul5b || fail "addr B"
ip netns exec "$A" ip link set ul5a up || fail "up ul5a"
ip netns exec "$B" ip link set ul5b up || fail "up ul5b"
sleep 3

echo '===UNDERLAY IPv6 PING==='
ip netns exec "$A" ping6 -c 3 -W 2 2001:db8:5::2
echo "underlay_ping_rc=$?"

# One Linux bridge per namespace.
ip netns exec "$A" ip link add br5a type bridge || fail "bridge A"
ip netns exec "$B" ip link add br5b type bridge || fail "bridge B"
ip netns exec "$A" ip link set br5a up || fail "up br5a"
ip netns exec "$B" ip link set br5b up || fail "up br5b"

# Tenant endpoints are veth pairs inside each namespace; tn5a is the
# bridge port, tn5a-p is the tenant NIC carrying the tenant addresses.
ip netns exec "$A" ip link add tn5a type veth peer name tn5a-p || fail "tenant veth A"
ip netns exec "$B" ip link add tn5b type veth peer name tn5b-p || fail "tenant veth B"
ip netns exec "$A" ip link set tn5a master br5a || fail "attach tn5a"
ip netns exec "$B" ip link set tn5b master br5b || fail "attach tn5b"
ip netns exec "$A" ip addr add 192.0.2.1/24 dev tn5a-p || fail "tenant v4 A"
ip netns exec "$B" ip addr add 192.0.2.2/24 dev tn5b-p || fail "tenant v4 B"
ip netns exec "$A" ip -6 addr add 2001:db8:50::1/64 dev tn5a-p || fail "tenant v6 A"
ip netns exec "$B" ip -6 addr add 2001:db8:50::2/64 dev tn5b-p || fail "tenant v6 B"

# One traditional VXLAN device per namespace, VNI 5001, IPv6 outer.
ip netns exec "$A" ip link add vx5a type vxlan id 5001 local 2001:db8:5::1 remote 2001:db8:5::2 dstport 4789 dev ul5a || fail "vxlan A"
ip netns exec "$B" ip link add vx5b type vxlan id 5001 local 2001:db8:5::2 remote 2001:db8:5::1 dstport 4789 dev ul5b || fail "vxlan B"
ip netns exec "$A" ip link set vx5a master br5a || fail "attach vx5a"
ip netns exec "$B" ip link set vx5b master br5b || fail "attach vx5b"

for d in tn5a tn5a-p; do
    ip netns exec "$A" ip link set dev "$d" mtu 1430 || fail "mtu $d A"
done
for d in tn5b tn5b-p; do
    ip netns exec "$B" ip link set dev "$d" mtu 1430 || fail "mtu $d B"
done
ip netns exec "$A" ip link set dev vx5a mtu 1430 || fail "mtu vx5a"
ip netns exec "$B" ip link set dev vx5b mtu 1430 || fail "mtu vx5b"
ip netns exec "$A" ip link set dev br5a mtu 1430 || true
ip netns exec "$B" ip link set dev br5b mtu 1430 || true

ip netns exec "$A" ip link set tn5a up
ip netns exec "$A" ip link set tn5a-p up
ip netns exec "$A" ip link set vx5a up
ip netns exec "$B" ip link set tn5b up
ip netns exec "$B" ip link set tn5b-p up
ip netns exec "$B" ip link set vx5b up

echo '===TOPOLOGY A==='
ip netns exec "$A" ip -brief link
ip netns exec "$A" ip -brief addr
echo '===TOPOLOGY B==='
ip netns exec "$B" ip -brief link
ip netns exec "$B" ip -brief addr
if command -v "$BRCTL" >/dev/null 2>&1; then
    echo '===BRIDGES BEFORE==='
    ip netns exec "$A" "$BRCTL" show
    ip netns exec "$B" "$BRCTL" show
else
    echo '===BRIDGES BEFORE=== (brctl not found; using ip)'
    ip netns exec "$A" ip -brief link show br5a
    ip netns exec "$B" ip -brief link show br5b
fi

echo '===TENANT IPv6 PING OVER VXLAN==='
ip netns exec "$A" ping6 -c 5 -W 2 -s 1300 -I 2001:db8:50::1 2001:db8:50::2
echo "tenant_v6_ping_rc=$?"
echo '===TENANT IPv4 PING OVER VXLAN==='
ip netns exec "$A" ping -c 5 -W 2 -s 1300 -I 192.0.2.1 192.0.2.2
echo "tenant_v4_ping_rc=$?"

echo '===AF_BRIDGE FDB AFTER==='
ip netns exec "$A" ip -f bridge neigh show dev vx5a
ip netns exec "$B" ip -f bridge neigh show dev vx5b
if command -v "$BRCTL" >/dev/null 2>&1; then
    ip netns exec "$A" "$BRCTL" showmacs br5a
    ip netns exec "$B" "$BRCTL" showmacs br5b
fi

echo '===LINK COUNTERS==='
ip netns exec "$A" ip -s link show ul5a
ip netns exec "$A" ip -s link show vx5a
ip netns exec "$B" ip -s link show ul5b
ip netns exec "$B" ip -s link show vx5b

echo '===H2 TOPOLOGY LEFT IN PLACE==='
