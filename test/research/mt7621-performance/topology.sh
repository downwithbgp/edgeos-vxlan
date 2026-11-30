#!/bin/bash
# Phase VII research topology: host A/B namespaces <-> ER-X research namespace.
#
# Research-only. It creates a macvlan on the ER-X LAN SVI and macvlans on the
# host NIC, all moved into private namespaces. It does not change production
# addressing, routes, firewall or offload settings.
#
# Usage:
#   sudo ERX_HOST=ubnt@<router> HOST_IF=<host-nic> ERX_PARENT=<erx-lan-svi> \
#       ./topology.sh up|down|status
#
# Environment:
#   ERX_HOST    SSH target for the ER-X (required)
#   HOST_IF     host interface carrying the ER-X LAN VLAN (required)
#   ERX_PARENT  ER-X LAN VLAN SVI, e.g. switch0.<vid> (required for up/down)
#
# Addressing is documentation-only:
#   A 198.51.100.2/24, 2001:db8:7a::2/64
#   B 203.0.113.2/24,  2001:db8:7b::2/64
#   ER-X 198.51.100.1/32, 203.0.113.1/32, 2001:db8:7a::1/128, 2001:db8:7b::1/128

set -u

ERX_HOST=${ERX_HOST:-}
HOST_IF=${HOST_IF:-}
ERX_PARENT=${ERX_PARENT:-}
ACTION=${1:-}

A4=198.51.100.2
B4=203.0.113.2
RA4=198.51.100.1
RB4=203.0.113.1
A6=2001:db8:7a::2
B6=2001:db8:7b::2
RA6=2001:db8:7a::1
RB6=2001:db8:7b::1

die() { printf '%s\n' "$*" >&2; exit 1; }

run() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        sudo -n "$@"
    fi
}

require_common() {
    [ -n "$ERX_HOST" ] || die "ERX_HOST is required"
    [ -n "$HOST_IF" ] || die "HOST_IF is required"
    command -v ip >/dev/null 2>&1 || die "iproute2 is required"
    command -v ssh >/dev/null 2>&1 || die "ssh is required"
}

erx() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" "sudo -n bash -c '$*'"
}

erx_script() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n bash -s'
}

up() {
    require_common
    [ -n "$ERX_PARENT" ] || die "ERX_PARENT is required for up"

    erx 'true' >/dev/null 2>&1 || die "cannot run passwordless sudo on $ERX_HOST"

    printf '%s\n' "creating ER-X research namespace"
    erx_script <<EOF
set -e
ip netns del vxres7 2>/dev/null || true
ip link del mv7 2>/dev/null || true
ip netns add vxres7
ip link add link "$ERX_PARENT" name mv7 type macvlan mode bridge
ip link set mv7 netns vxres7
ip netns exec vxres7 ip link set lo up
ip netns exec vxres7 ip link set mv7 up
ip netns exec vxres7 ip addr add ${RA4}/32 dev mv7
ip netns exec vxres7 ip addr add ${RB4}/32 dev mv7
ip netns exec vxres7 ip -6 addr add ${RA6}/128 dev mv7 nodad
ip netns exec vxres7 ip -6 addr add ${RB6}/128 dev mv7 nodad
ip netns exec vxres7 ip route replace 198.51.100.0/24 dev mv7
ip netns exec vxres7 ip route replace 203.0.113.0/24 dev mv7
ip netns exec vxres7 ip -6 route replace 2001:db8:7a::/64 dev mv7
ip netns exec vxres7 ip -6 route replace 2001:db8:7b::/64 dev mv7
ip netns exec vxres7 sysctl -w net.ipv4.ip_forward=1 >/dev/null
ip netns exec vxres7 sysctl -w net.ipv6.conf.all.forwarding=1 >/dev/null
ip netns exec vxres7 sysctl -w net.ipv4.conf.mv7.send_redirects=0 >/dev/null
ip netns exec vxres7 sysctl -w net.ipv4.conf.all.send_redirects=0 >/dev/null
ip netns exec vxres7 sysctl -w net.ipv4.conf.mv7.rp_filter=0 >/dev/null
ip netns exec vxres7 sysctl -w net.ipv6.conf.mv7.accept_ra=0 >/dev/null
EOF

    printf '%s\n' "creating host A and B namespaces"
    run ip netns del p7a 2>/dev/null || true
    run ip netns del p7b 2>/dev/null || true
    run ip link del mva7 2>/dev/null || true
    run ip link del mvb7 2>/dev/null || true

    run ip netns add p7a
    run ip link add link "$HOST_IF" name mva7 type macvlan mode bridge
    run ip link set mva7 netns p7a
    run ip netns exec p7a ip link set lo up
    run ip netns exec p7a ip link set mva7 up
    run ip netns exec p7a ip addr add ${A4}/24 dev mva7
    run ip netns exec p7a ip -6 addr add ${A6}/64 dev mva7 nodad
    run ip netns exec p7a ip route add default via ${RA4} dev mva7
    run ip netns exec p7a ip -6 route add default via ${RA6} dev mva7
    run ip netns exec p7a sysctl -w net.ipv4.conf.mva7.rp_filter=0 >/dev/null
    run ip netns exec p7a sysctl -w net.ipv4.conf.all.accept_redirects=0 >/dev/null
    run ip netns exec p7a sysctl -w net.ipv4.conf.mva7.accept_redirects=0 >/dev/null
    run ip netns exec p7a sysctl -w net.ipv6.conf.all.accept_redirects=0 >/dev/null
    run ip netns exec p7a sysctl -w net.ipv6.conf.mva7.accept_redirects=0 >/dev/null
    run ip netns exec p7a sysctl -w net.ipv6.conf.mva7.accept_ra=0 >/dev/null

    run ip netns add p7b
    run ip link add link "$HOST_IF" name mvb7 type macvlan mode bridge
    run ip link set mvb7 netns p7b
    run ip netns exec p7b ip link set lo up
    run ip netns exec p7b ip link set mvb7 up
    run ip netns exec p7b ip addr add ${B4}/24 dev mvb7
    run ip netns exec p7b ip -6 addr add ${B6}/64 dev mvb7 nodad
    run ip netns exec p7b ip route add default via ${RB4} dev mvb7
    run ip netns exec p7b ip -6 route add default via ${RB6} dev mvb7
    run ip netns exec p7b sysctl -w net.ipv4.conf.mvb7.rp_filter=0 >/dev/null
    run ip netns exec p7b sysctl -w net.ipv4.conf.all.accept_redirects=0 >/dev/null
    run ip netns exec p7b sysctl -w net.ipv4.conf.mvb7.accept_redirects=0 >/dev/null
    run ip netns exec p7b sysctl -w net.ipv6.conf.all.accept_redirects=0 >/dev/null
    run ip netns exec p7b sysctl -w net.ipv6.conf.mvb7.accept_redirects=0 >/dev/null
    run ip netns exec p7b sysctl -w net.ipv6.conf.mvb7.accept_ra=0 >/dev/null

    status
}

down() {
    require_common
    printf '%s\n' "removing host namespaces"
    run ip netns del p7a 2>/dev/null || true
    run ip netns del p7b 2>/dev/null || true
    run ip link del mva7 2>/dev/null || true
    run ip link del mvb7 2>/dev/null || true
    printf '%s\n' "removing ER-X research namespace and monitor files"
    erx_script <<'EOF'
set -u
ip netns del vxres7 2>/dev/null || true
ip link del mv7 2>/dev/null || true
rm -f /tmp/vxres7-monitor.sh /tmp/vxres7-monitor.run /tmp/vxres7-monitor.log /tmp/vxres7-monitor.pid
EOF
}

status() {
    require_common
    printf '%s\n' "=== host A ==="
    run ip netns exec p7a ip -br addr 2>/dev/null || true
    run ip netns exec p7a ip route show 2>/dev/null || true
    run ip netns exec p7a ip -6 route show 2>/dev/null || true
    printf '%s\n' "=== host B ==="
    run ip netns exec p7b ip -br addr 2>/dev/null || true
    run ip netns exec p7b ip route show 2>/dev/null || true
    run ip netns exec p7b ip -6 route show 2>/dev/null || true
    printf '%s\n' "=== ER-X research namespace ==="
    erx 'ip netns exec vxres7 ip -br addr; ip netns exec vxres7 ip route show; ip netns exec vxres7 ip -6 route show' 2>/dev/null || true
}

case "$ACTION" in
    up) up ;;
    down) down ;;
    status) status ;;
    *) die "usage: $0 up|down|status (with ERX_HOST, HOST_IF and ERX_PARENT as needed)" ;;
esac
