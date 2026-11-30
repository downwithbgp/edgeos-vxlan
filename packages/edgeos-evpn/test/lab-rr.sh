#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# lab-rr.sh -- external native-reference FRR route reflector for the
# three-site integration test.  This is a test fixture, not part of
# edgeos-evpn and not an EdgeOS configuration.

set -u
RR_ADDR=${RR_ADDR:-2001:db8:10::254/64}
RR_PEERS=${RR_PEERS:-"2001:db8:10::1 2001:db8:10::2 2001:db8:10::3"}
LAB=${RR_LAB_DIR:-/tmp/rr}

mkdir -p "$LAB/rr" /opt/frr-ref/etc/frr
mkdir -p /opt/frr-ref/var/run/frr/rr /opt/frr-ref/var/lib/frr/rr
: >/opt/frr-ref/etc/frr/mgmtd.conf
ip link add link eth0 name eth0.10 type vlan id 10 2>/dev/null || true
ip link set eth0.10 up
ip link set eth0 up
ip addr add "$RR_ADDR" dev eth0.10 2>/dev/null || true

cat >"$LAB/zebra.conf" <<'EOF'
frr version 10.7.1
frr defaults traditional
hostname rr
!
EOF
{
    printf 'frr version 10.7.1\n'
    printf 'frr defaults traditional\n'
    printf 'hostname rr\n!\n'
    printf 'router bgp 65010\n'
    printf ' bgp router-id 10.0.0.254\n'
    printf ' no bgp default ipv4-unicast\n'
    printf ' no bgp ebgp-requires-policy\n'
    for p in $RR_PEERS; do
        printf ' neighbor %s remote-as 65010\n' "$p"
        printf ' neighbor %s update-source eth0.10\n' "$p"
    done
    printf ' !\n address-family ipv6 unicast\n'
    for p in $RR_PEERS; do
        printf '  neighbor %s activate\n' "$p"
    done
    printf ' exit-address-family\n'
    printf ' !\n address-family l2vpn evpn\n'
    for p in $RR_PEERS; do
        printf '  neighbor %s activate\n' "$p"
        printf '  neighbor %s route-reflector-client\n' "$p"
    done
    printf ' exit-address-family\n!\n'
} >"$LAB/bgpd.conf"
: >"$LAB/rr/vtysh.conf"
: >"$LAB/rr/frr.conf"

/opt/frr-ref/sbin/mgmtd -N rr -P 0 >"$LAB/mgmtd.log" 2>&1 &
/opt/frr-ref/sbin/zebra -N rr -P 0 -f "$LAB/zebra.conf" >"$LAB/zebra.log" 2>&1 &
sleep 2
/opt/frr-ref/sbin/bgpd -N rr -P 0 -f "$LAB/bgpd.conf" >"$LAB/bgpd.log" 2>&1 &
for _ in $(seq 1 30); do
    if /opt/frr-ref/bin/vtysh -N rr --config_dir "$LAB" -c 'show version' >/dev/null 2>&1; then
        break
    fi
    sleep 1
done
echo ready >"$LAB/ready"
sleep infinity
