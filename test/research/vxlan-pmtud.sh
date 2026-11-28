#!/bin/bash
# VXLAN routed-underlay PMTU research harness (ENG-IPV6-09).
#
# This is a standalone research harness, not a qualification suite.  It builds
# a five-namespace topology with an asymmetric, direction-specific routed
# underlay so that the bottleneck is on the transit router's egress, not on the
# transmitting VTEP interface:
#
#   ep-a --- vtep-a --- transit --- vtep-b --- ep-b
#              |  \       |  \       |  /
#              |   \______/   \______|/
#              |      A->B path  B->A path
#              vxlan6001 (routed or bridged)
#
# Underlay paths:
#   A->B: vtep-a eth1 -> transit eth0 -> transit eth3 (bottleneck) -> vtep-b eth2
#   B->A: vtep-b eth1 -> transit eth2 -> transit eth1 (bottleneck) -> vtep-a eth2
#
# Every VTEP underlay interface stays at 1500.  Only the transit egress MTU is
# reduced, so the constraint is genuinely intermediate.
#
# Requires root/CAP_NET_ADMIN, iproute2, iputils-ping, iperf3, tcpdump,
# ethtool and Python 3.  All changes are confined to private netns.
#
# Environment:
#   PMTUD_MODE=routed|bridged          default routed
#   PMTUD_UNDERLAY=v6|v4               default v6
#   PMTUD_AB_MTU=<n>                   A->B transit egress MTU (default 1500)
#   PMTUD_BA_MTU=<n>                   B->A transit egress MTU (default 1500)
#   PMTUD_VXLAN_MTU=<n>                VXLAN/bridge MTU (default 1430 v6, 1450 v4)
#   PMTUD_ENDPOINT_MTU=<n>             endpoint interface MTU (default 1500)
#   PMTUD_PAYLOADS=<csv>               ping payload sizes
#   PMTUD_TESTS=<csv>                  sizes,tcp,udp,change,recovery (default sizes,tcp)
#   PMTUD_OFFLOAD=on|off               default on
#   PMTUD_SUPPRESS_PTB=0|1             drop PTB on transit (default 0)
#   PMTUD_MTU_EXPIRES=<seconds>        IPv6 PMTU exception timer (default unset)
#   PMTUD_EVIDENCE_DIR=<dir>           required; must be empty or absent
#   PMTUD_SUFFIX=<alnum, <=6>          namespace/link suffix
#   PMTUD_TCP_SECONDS=<n>              default 3
#   PMTUD_KEEP=0|1                     keep namespaces (default 0)
#   PMTUD_CAPTURE=0|1                  default 1
#
# Evidence is written to PMTUD_EVIDENCE_DIR: run.env, topology.txt,
# results.tsv, state-*.txt, captures/*.pcap and captures/*.txt, summary.txt.

set -u

MODE=${PMTUD_MODE:-routed}
UNDERLAY=${PMTUD_UNDERLAY:-v6}
AB_MTU=${PMTUD_AB_MTU:-1500}
BA_MTU=${PMTUD_BA_MTU:-1500}
if [ "$UNDERLAY" = "v4" ]; then
    VXLAN_MTU=${PMTUD_VXLAN_MTU:-1450}
else
    VXLAN_MTU=${PMTUD_VXLAN_MTU:-1430}
fi
ENDPOINT_MTU=${PMTUD_ENDPOINT_MTU:-1500}
PAYLOADS=${PMTUD_PAYLOADS:-56,1332,1333,1382,1383}
TESTS=${PMTUD_TESTS:-sizes,tcp}
OFFLOAD=${PMTUD_OFFLOAD:-on}
SUPPRESS_PTB=${PMTUD_SUPPRESS_PTB:-0}
MTU_EXPIRES=${PMTUD_MTU_EXPIRES:-}
EVIDENCE_DIR=${PMTUD_EVIDENCE_DIR:-}
SUFFIX=${PMTUD_SUFFIX:-}
TCP_SECONDS=${PMTUD_TCP_SECONDS:-3}
KEEP=${PMTUD_KEEP:-0}
CAPTURE=${PMTUD_CAPTURE:-1}
CAPTURE_PACKETS=${PMTUD_CAPTURE_PACKETS:-100}
CAPTURE_SECONDS=${PMTUD_CAPTURE_SECONDS:-15}
REVERSE=${PMTUD_REVERSE:-1}
UDP_PAYLOAD=${PMTUD_UDP_PAYLOAD:-1332}
CHANGE_MTU=${PMTUD_CHANGE_MTU:-1450}
RECOVERY_LOW=${PMTUD_RECOVERY_LOW:-1450}
RECOVERY_HIGH=${PMTUD_RECOVERY_HIGH:-1500}

case "$MODE" in routed | bridged) ;; *) echo "PMTUD_MODE must be routed or bridged" >&2; exit 2 ;; esac
case "$UNDERLAY" in v6 | v4) ;; *) echo "PMTUD_UNDERLAY must be v6 or v4" >&2; exit 2 ;; esac
case "$OFFLOAD" in on | off) ;; *) echo "PMTUD_OFFLOAD must be on or off" >&2; exit 2 ;; esac
case "$SUPPRESS_PTB" in 0 | 1) ;; *) echo "PMTUD_SUPPRESS_PTB must be 0 or 1" >&2; exit 2 ;; esac
case "$KEEP" in 0 | 1) ;; *) echo "PMTUD_KEEP must be 0 or 1" >&2; exit 2 ;; esac
case "$CAPTURE" in 0 | 1) ;; *) echo "PMTUD_CAPTURE must be 0 or 1" >&2; exit 2 ;; esac
case "$UDP_PAYLOAD" in '' | *[!0-9]*) echo "PMTUD_UDP_PAYLOAD must be numeric" >&2; exit 2 ;; esac
case "$CHANGE_MTU" in '' | *[!0-9]*) echo "PMTUD_CHANGE_MTU must be numeric" >&2; exit 2 ;; esac
case "$RECOVERY_LOW" in '' | *[!0-9]*) echo "PMTUD_RECOVERY_LOW must be numeric" >&2; exit 2 ;; esac
case "$RECOVERY_HIGH" in '' | *[!0-9]*) echo "PMTUD_RECOVERY_HIGH must be numeric" >&2; exit 2 ;; esac
[ -n "$EVIDENCE_DIR" ] || { echo "PMTUD_EVIDENCE_DIR is required" >&2; exit 2; }
[ -n "$SUFFIX" ] || SUFFIX=$(printf '%s' "$$" | tail -c 6)
case "$SUFFIX" in '' | *[!A-Za-z0-9]*) echo "PMTUD_SUFFIX must be alphanumeric" >&2; exit 2 ;; esac
[ "${#SUFFIX}" -le 6 ] || { echo "PMTUD_SUFFIX must be at most 6 characters" >&2; exit 2; }

NS_EPA="epa$SUFFIX"
NS_VTA="vta$SUFFIX"
NS_TR="tr$SUFFIX"
NS_VTB="vtb$SUFFIX"
NS_EPB="epb$SUFFIX"
ALL_NS=("$NS_EPA" "$NS_VTA" "$NS_TR" "$NS_VTB" "$NS_EPB")
VX="vx$SUFFIX"
BR="br$SUFFIX"

VXLAN_ID=6001
OVERLAY_A=2001:db8:100::a
OVERLAY_B=2001:db8:100::b
OVERLAY_EPA=2001:db8:100::2
OVERLAY_EPB=2001:db8:100::3
if [ "$MODE" = "routed" ]; then
    TARGET_EPB=2001:db8:2::2
    TARGET_EPA=2001:db8:1::2
else
    TARGET_EPB=$OVERLAY_EPB
    TARGET_EPA=$OVERLAY_EPA
fi

PASS=0
FAIL=0
SKIP=0
CAPTURE_PIDS=()
CAPTURE_NS=()
CREATED_NS=()
CAPTURE_N=0
SERVER_PIDS=()
RESULTS="$EVIDENCE_DIR/results.tsv"

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
nsrun() { local ns=$1; shift; ip netns exec "$ns" "$@"; }

ok() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$*"; printf 'PASS\t%s\n' "$*" >>"$RESULTS"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*"; printf 'FAIL\t%s\n' "$*" >>"$RESULTS"; }
note() { printf 'NOTE: %s\n' "$*"; printf 'NOTE\t%s\n' "$*" >>"$RESULTS"; }

# shellcheck disable=SC2317  # cleanup is invoked through the EXIT/INT/TERM traps
cleanup()
{
    local pid ns
    trap - EXIT INT TERM HUP
    for pid in "${CAPTURE_PIDS[@]:-}"; do kill -TERM "$pid" 2>/dev/null || true; done
    for pid in "${SERVER_PIDS[@]:-}"; do kill -TERM "$pid" 2>/dev/null || true; done
    if [ "$KEEP" = "1" ]; then
        printf 'KEEP=1: namespaces left in place: %s\n' "${ALL_NS[*]}" >&2
        return 0
    fi
    for ns in "${ALL_NS[@]}"; do ip netns del "$ns" 2>/dev/null || true; done
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM HUP

preflight()
{
    local cmd
    [ "$(id -u)" -eq 0 ] || die "root/CAP_NET_ADMIN required"
    for cmd in ip ping iperf3 tcpdump ethtool python3 timeout awk sed grep sort cut tr wc sysctl iptables ip6tables; do
        command -v "$cmd" >/dev/null 2>&1 || die "required command missing: $cmd"
    done
    for ns in "${ALL_NS[@]}"; do
        if ip netns list 2>/dev/null | awk '{print $1}' | grep -qx "$ns"; then
            die "refusing to reuse existing namespace $ns"
        fi
    done
    [ ! -e "$EVIDENCE_DIR" ] || [ -z "$(find "$EVIDENCE_DIR" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ] ||
        die "PMTUD_EVIDENCE_DIR must be empty: $EVIDENCE_DIR"
    mkdir -p "$EVIDENCE_DIR/captures" || die "cannot create evidence directory"
    : >"$RESULTS"
    {
        printf 'date_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'uname=%s\n' "$(uname -a)"
        printf 'ip=%s\n' "$(ip -V 2>&1)"
        printf 'ping=%s\n' "$(ping -V 2>&1 | sed -n '1p')"
        printf 'iperf3=%s\n' "$(iperf3 --version 2>&1 | sed -n '1p')"
        printf 'tcpdump=%s\n' "$(tcpdump --version 2>&1 | sed -n '1p')"
        printf 'mode=%s\nunderlay=%s\nab_mtu=%s\nba_mtu=%s\nvxlan_mtu=%s\nendpoint_mtu=%s\n' \
            "$MODE" "$UNDERLAY" "$AB_MTU" "$BA_MTU" "$VXLAN_MTU" "$ENDPOINT_MTU"
        printf 'payloads=%s\ntests=%s\noffload=%s\nsuppress_ptb=%s\nmtu_expires=%s\nudp_payload=%s\nchange_mtu=%s\nrecovery_low=%s\nrecovery_high=%s\n' \
            "$PAYLOADS" "$TESTS" "$OFFLOAD" "$SUPPRESS_PTB" "${MTU_EXPIRES:-unset}" "$UDP_PAYLOAD" "$CHANGE_MTU" "$RECOVERY_LOW" "$RECOVERY_HIGH"
        printf 'suffix=%s\n' "$SUFFIX"
    } >"$EVIDENCE_DIR/run.env"
}

create_ns()
{
    local ns=$1
    ip netns add "$ns" || die "cannot create $ns"
    CREATED_NS+=("$ns")
    nsrun "$ns" ip link set lo up || die "cannot bring up lo in $ns"
    nsrun "$ns" sysctl -qw net.ipv6.conf.all.accept_ra=0
    nsrun "$ns" sysctl -qw net.ipv6.conf.all.autoconf=0
    nsrun "$ns" sysctl -qw net.ipv6.conf.all.accept_redirects=0
    nsrun "$ns" sysctl -qw net.ipv6.conf.all.forwarding=0
    nsrun "$ns" sysctl -qw net.ipv4.ip_forward=0
    # The research topology deliberately uses different paths per direction.
    # Disable reverse-path filtering so asymmetric routing is not mistaken for
    # a dataplane defect.
    nsrun "$ns" sysctl -qw net.ipv4.conf.all.rp_filter=0 2>/dev/null || true
    nsrun "$ns" sysctl -qw net.ipv4.conf.default.rp_filter=0 2>/dev/null || true
    nsrun "$ns" sysctl -qw net.ipv6.conf.all.rp_filter=0 2>/dev/null || true
}

veth_to()
{
    # veth_to <host-name-1> <ns-1> <inside-name-1> <host-name-2> <ns-2> <inside-name-2>
    local h1=$1 ns1=$2 i1=$3 h2=$4 ns2=$5 i2=$6
    ip link add "$h1" type veth peer name "$h2" || die "cannot create veth $h1/$h2"
    ip link set "$h1" netns "$ns1" || die "cannot move $h1"
    ip link set "$h2" netns "$ns2" || die "cannot move $h2"
    ip -n "$ns1" link set "$h1" name "$i1" || die "cannot rename $h1"
    ip -n "$ns2" link set "$h2" name "$i2" || die "cannot rename $h2"
}

link_up() { local ns=$1 i=$2; nsrun "$ns" ip link set "$i" up || die "cannot up $i in $ns"; }
set_mtu() { local ns=$1 i=$2 m=$3; nsrun "$ns" ip link set "$i" mtu "$m" || die "cannot set mtu $m on $i in $ns"; }
addr6() { local ns=$1 a=$2 i=$3; nsrun "$ns" ip -6 addr replace "$a" nodad dev "$i" || die "cannot add $a on $i in $ns"; }
addr4() { local ns=$1 a=$2 i=$3; nsrun "$ns" ip -4 addr replace "$a" dev "$i" || die "cannot add $a on $i in $ns"; }
# shellcheck disable=SC2086
route6() { local ns=$1 r=$2; nsrun "$ns" ip -6 route replace $r || die "cannot add v6 route '$r' in $ns"; }
# shellcheck disable=SC2086
route4() { local ns=$1 r=$2; nsrun "$ns" ip -4 route replace $r || die "cannot add v4 route '$r' in $ns"; }
sysctl_ns() { local ns=$1 k=$2 v=$3; nsrun "$ns" sysctl -qw "$k=$v" || die "cannot set $k=$v in $ns"; }

setup_topology()
{
    local ns
    for ns in "${ALL_NS[@]}"; do create_ns "$ns"; done
    # ep-a <-> vtep-a
    veth_to "ea$SUFFIX" "$NS_EPA" eth0 "aa$SUFFIX" "$NS_VTA" eth0
    # vtep-a <-> transit, two paths
    veth_to "a1$SUFFIX" "$NS_VTA" eth1 "t1$SUFFIX" "$NS_TR" eth0
    veth_to "a2$SUFFIX" "$NS_VTA" eth2 "t2$SUFFIX" "$NS_TR" eth1
    # transit <-> vtep-b, two paths
    veth_to "t3$SUFFIX" "$NS_TR" eth2 "b1$SUFFIX" "$NS_VTB" eth1
    veth_to "t4$SUFFIX" "$NS_TR" eth3 "b2$SUFFIX" "$NS_VTB" eth2
    # vtep-b <-> ep-b
    veth_to "bb$SUFFIX" "$NS_VTB" eth0 "eb$SUFFIX" "$NS_EPB" eth0

    for ns in "${ALL_NS[@]}"; do
        local i
        for i in $(nsrun "$ns" ls /sys/class/net); do
            case "$i" in
                eth*)
                    nsrun "$ns" ip link set "$i" mtu 1500 2>/dev/null || true
                    nsrun "$ns" ip link set "$i" up || die "cannot bring up $i in $ns"
                    ;;
                lo) nsrun "$ns" ip link set "$i" up 2>/dev/null || true ;;
            esac
        done
    done

    # Enable forwarding only where a router/VTEP is expected.
    sysctl_ns "$NS_VTA" net.ipv6.conf.all.forwarding 1
    sysctl_ns "$NS_VTB" net.ipv6.conf.all.forwarding 1
    sysctl_ns "$NS_TR" net.ipv6.conf.all.forwarding 1
    if [ "$UNDERLAY" = "v4" ]; then
        sysctl_ns "$NS_VTA" net.ipv4.ip_forward 1
        sysctl_ns "$NS_VTB" net.ipv4.ip_forward 1
        sysctl_ns "$NS_TR" net.ipv4.ip_forward 1
    fi

    # Access links stay IPv6 regardless of the underlay family.
    addr6 "$NS_EPA" 2001:db8:1::2/64 eth0
    addr6 "$NS_VTA" 2001:db8:1::1/64 eth0
    addr6 "$NS_VTB" 2001:db8:2::1/64 eth0
    addr6 "$NS_EPB" 2001:db8:2::2/64 eth0

    # Bottleneck MTUs live on the transit egress only.  VTEP interfaces stay 1500.
    set_mtu "$NS_TR" eth3 "$AB_MTU"
    set_mtu "$NS_TR" eth1 "$BA_MTU"
}

configure_underlay_v6()
{
    addr6 "$NS_VTA" 2001:db8:ff::a/128 lo
    addr6 "$NS_VTB" 2001:db8:ff::b/128 lo

    addr6 "$NS_VTA" 2001:db8:aa:1::a/64 eth1
    addr6 "$NS_TR" 2001:db8:aa:1::1/64 eth0
    addr6 "$NS_VTA" 2001:db8:aa:2::a/64 eth2
    addr6 "$NS_TR" 2001:db8:aa:2::1/64 eth1
    addr6 "$NS_VTB" 2001:db8:bb:1::b/64 eth1
    addr6 "$NS_TR" 2001:db8:bb:1::1/64 eth2
    addr6 "$NS_VTB" 2001:db8:bb:2::b/64 eth2
    addr6 "$NS_TR" 2001:db8:bb:2::1/64 eth3

    route6 "$NS_VTA" "2001:db8:ff::b/128 via 2001:db8:aa:1::1 dev eth1"
    route6 "$NS_VTB" "2001:db8:ff::a/128 via 2001:db8:bb:1::1 dev eth1"
    route6 "$NS_TR" "2001:db8:ff::b/128 via 2001:db8:bb:2::b dev eth3"
    route6 "$NS_TR" "2001:db8:ff::a/128 via 2001:db8:aa:2::a dev eth1"
    OUTER_A=2001:db8:ff::a
    OUTER_B=2001:db8:ff::b
}

configure_underlay_v4()
{
    addr4 "$NS_VTA" 203.0.113.100/32 lo
    addr4 "$NS_VTB" 203.0.113.101/32 lo

    addr4 "$NS_VTA" 203.0.113.1/30 eth1
    addr4 "$NS_TR" 203.0.113.2/30 eth0
    addr4 "$NS_VTA" 203.0.113.5/30 eth2
    addr4 "$NS_TR" 203.0.113.6/30 eth1
    addr4 "$NS_VTB" 203.0.113.9/30 eth1
    addr4 "$NS_TR" 203.0.113.10/30 eth2
    addr4 "$NS_VTB" 203.0.113.13/30 eth2
    addr4 "$NS_TR" 203.0.113.14/30 eth3

    route4 "$NS_VTA" "203.0.113.101/32 via 203.0.113.2 dev eth1"
    route4 "$NS_VTB" "203.0.113.100/32 via 203.0.113.10 dev eth1"
    route4 "$NS_TR" "203.0.113.101/32 via 203.0.113.13 dev eth3"
    route4 "$NS_TR" "203.0.113.100/32 via 203.0.113.5 dev eth1"
    OUTER_A=203.0.113.100
    OUTER_B=203.0.113.101
}

create_vxlan_routed()
{
    nsrun "$NS_VTA" ip link add "$VX" type vxlan id "$VXLAN_ID" \
        local "$OUTER_A" remote "$OUTER_B" dstport 4789 || die "cannot create vxlan A"
    nsrun "$NS_VTB" ip link add "$VX" type vxlan id "$VXLAN_ID" \
        local "$OUTER_B" remote "$OUTER_A" dstport 4789 || die "cannot create vxlan B"
    set_mtu "$NS_VTA" "$VX" "$VXLAN_MTU"
    set_mtu "$NS_VTB" "$VX" "$VXLAN_MTU"
    link_up "$NS_VTA" "$VX"
    link_up "$NS_VTB" "$VX"
    addr6 "$NS_VTA" "$OVERLAY_A/64" "$VX"
    addr6 "$NS_VTB" "$OVERLAY_B/64" "$VX"
    route6 "$NS_VTA" "2001:db8:2::/64 via $OVERLAY_B dev $VX"
    route6 "$NS_VTB" "2001:db8:1::/64 via $OVERLAY_A dev $VX"
    route6 "$NS_EPA" "default via 2001:db8:1::1 dev eth0"
    route6 "$NS_EPB" "default via 2001:db8:2::1 dev eth0"
    note "routed overlay underlay=$UNDERLAY vxlan_mtu=$VXLAN_MTU"
}

create_vxlan_bridged()
{
    nsrun "$NS_VTA" ip link add "$VX" type vxlan id "$VXLAN_ID" \
        local "$OUTER_A" remote "$OUTER_B" dstport 4789 || die "cannot create vxlan A"
    nsrun "$NS_VTB" ip link add "$VX" type vxlan id "$VXLAN_ID" \
        local "$OUTER_B" remote "$OUTER_A" dstport 4789 || die "cannot create vxlan B"
    set_mtu "$NS_VTA" "$VX" "$VXLAN_MTU"
    set_mtu "$NS_VTB" "$VX" "$VXLAN_MTU"
    link_up "$NS_VTA" "$VX"
    link_up "$NS_VTB" "$VX"
    nsrun "$NS_VTA" ip link add "$BR" type bridge || die "cannot create bridge A"
    nsrun "$NS_VTB" ip link add "$BR" type bridge || die "cannot create bridge B"
    set_mtu "$NS_VTA" "$BR" "$VXLAN_MTU"
    set_mtu "$NS_VTB" "$BR" "$VXLAN_MTU"
    nsrun "$NS_VTA" ip link set eth0 master "$BR" || die "cannot enslave A access"
    nsrun "$NS_VTB" ip link set eth0 master "$BR" || die "cannot enslave B access"
    nsrun "$NS_VTA" ip link set "$VX" master "$BR" || die "cannot enslave A vxlan"
    nsrun "$NS_VTB" ip link set "$VX" master "$BR" || die "cannot enslave B vxlan"
    link_up "$NS_VTA" "$BR"
    link_up "$NS_VTB" "$BR"
    addr6 "$NS_VTA" "$OVERLAY_A/64" "$BR"
    addr6 "$NS_VTB" "$OVERLAY_B/64" "$BR"
    # Bridged endpoints share the emulated L2 segment; no gateway is needed.
    addr6 "$NS_EPA" "$OVERLAY_EPA/64" eth0
    addr6 "$NS_EPB" "$OVERLAY_EPB/64" eth0
    nsrun "$NS_EPA" ip -6 route del default 2>/dev/null || true
    nsrun "$NS_EPB" ip -6 route del default 2>/dev/null || true
    note "bridged overlay underlay=$UNDERLAY vxlan_mtu=$VXLAN_MTU"
}

configure_offload()
{
    [ "$OFFLOAD" = "off" ] || { note "offloads left at kernel defaults"; return 0; }
    local ns i
    for ns in "${ALL_NS[@]}"; do
        for i in eth0 eth1 eth2 eth3; do
            nsrun "$ns" ip link show "$i" >/dev/null 2>&1 || continue
            nsrun "$ns" ethtool -K "$i" gso off gro off tso off 2>/dev/null || true
        done
    done
    for ns in "$NS_VTA" "$NS_VTB"; do
        nsrun "$ns" ethtool -K "$VX" tx off 2>/dev/null || true
    done
    note "offloads disabled on veth interfaces"
}

configure_ptb_suppression()
{
    [ "$SUPPRESS_PTB" = "1" ] || return 0
    if [ "$UNDERLAY" = "v6" ]; then
        nsrun "$NS_TR" ip6tables -I OUTPUT -p icmpv6 --icmpv6-type 2 -j DROP || die "cannot suppress ICMPv6 PTB"
        nsrun "$NS_TR" ip6tables -I FORWARD -p icmpv6 --icmpv6-type 2 -j DROP || die "cannot suppress forwarded ICMPv6 PTB"
    else
        nsrun "$NS_TR" iptables -I OUTPUT -p icmp --icmp-type fragmentation-needed -j DROP || die "cannot suppress ICMP frag-needed"
        nsrun "$NS_TR" iptables -I FORWARD -p icmp --icmp-type fragmentation-needed -j DROP || die "cannot suppress forwarded ICMP frag-needed"
    fi
    note "PTB suppression enabled on transit"
}

configure_mtu_timer()
{
    [ -n "$MTU_EXPIRES" ] || return 0
    sysctl_ns "$NS_VTA" net.ipv6.route.mtu_expires "$MTU_EXPIRES"
    sysctl_ns "$NS_VTB" net.ipv6.route.mtu_expires "$MTU_EXPIRES"
    note "net.ipv6.route.mtu_expires=$MTU_EXPIRES on VTEPs"
}

start_capture()
{
    local tag=$1 ns=$2 iface=$3
    [ "$CAPTURE" = "1" ] || return 0
    CAPTURE_N=$((CAPTURE_N + 1))
    local pcap log
    pcap="$EVIDENCE_DIR/captures/$(printf '%02d' "$CAPTURE_N")-$tag.pcap"
    log="$EVIDENCE_DIR/captures/$(printf '%02d' "$CAPTURE_N")-$tag.log"
    nsrun "$ns" timeout "$CAPTURE_SECONDS" tcpdump -ni "$iface" -s 1280 -c "$CAPTURE_PACKETS" -w "$pcap" >"$log" 2>&1 &
    local pid=$!
    CAPTURE_PIDS+=("$pid")
    CAPTURE_NS+=("$ns")
    local i=0
    while [ "$i" -lt 50 ]; do
        grep -q 'listening on' "$log" 2>/dev/null && return 0
        kill -0 "$pid" 2>/dev/null || return 0
        sleep 0.1
        i=$((i + 1))
    done
    return 0
}

stop_captures()
{
    local pid
    local ns
    for pid in "${CAPTURE_PIDS[@]:-}"; do kill -TERM "$pid" 2>/dev/null || true; done
    for ns in "${CAPTURE_NS[@]:-}"; do
        for pid in $(ip netns pids "$ns" 2>/dev/null || true); do
            kill -TERM "$pid" 2>/dev/null || true
        done
    done
    sleep 0.3
    CAPTURE_PIDS=()
    CAPTURE_NS=()
}

capture_text()
{
    local pcap
    for pcap in "$EVIDENCE_DIR"/captures/*.pcap; do
        [ -e "$pcap" ] || continue
        tcpdump -nvvv -r "$pcap" >"${pcap%.pcap}.txt" 2>&1 || true
    done
}

start_core_captures()
{
    [ "$CAPTURE" = "1" ] || return 0
    start_capture "epa-access" "$NS_EPA" eth0
    start_capture "vta-overlay" "$NS_VTA" "$VX"
    start_capture "vta-underlay-a1" "$NS_VTA" eth1
    start_capture "vta-underlay-a2" "$NS_VTA" eth2
    start_capture "vta-loopback" "$NS_VTA" lo
    start_capture "transit-a1-in" "$NS_TR" eth0
    start_capture "transit-b2-out" "$NS_TR" eth3
    start_capture "transit-b1-in" "$NS_TR" eth2
    start_capture "transit-a2-out" "$NS_TR" eth1
    start_capture "vtb-underlay-b2" "$NS_VTB" eth2
    start_capture "vtb-underlay-b1" "$NS_VTB" eth1
    start_capture "vtb-overlay" "$NS_VTB" "$VX"
    start_capture "epb-access" "$NS_EPB" eth0
}

snapshot_state()
{
    local label=$1 f="$EVIDENCE_DIR/state-$1.txt"
    {
        echo "=== $label $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
        echo "--- ns $NS_VTA routes ---"
        nsrun "$NS_VTA" ip -6 route show table all
        nsrun "$NS_VTA" ip -4 route show table all
        echo "--- ns $NS_VTA route get outer B ---"
        nsrun "$NS_VTA" ip -6 route get "$OUTER_B" 2>&1 || true
        nsrun "$NS_VTA" ip -4 route get "$OUTER_B" 2>&1 || true
        echo "--- ns $NS_VTA route get inner ep-b ---"
        nsrun "$NS_VTA" ip -6 route get "$TARGET_EPB" 2>&1 || true
        echo "--- ns $NS_VTB route get inner ep-a ---"
        nsrun "$NS_VTB" ip -6 route get "$TARGET_EPA" 2>&1 || true
        echo "--- ns $NS_VTA route cache ---"
        nsrun "$NS_VTA" ip -6 route show cache 2>&1 || true
        echo "--- ns $NS_VTA snmp6 ---"
        nsrun "$NS_VTA" cat /proc/net/snmp6 2>/dev/null | grep -E 'Ip6(In|Out)TooBig|Icmp6(In|Out)PktTooBig|Ip6Frag|Ip6Reasm|Ip6InFrag' || true
        echo "--- ns $NS_TR snmp6 ---"
        nsrun "$NS_TR" cat /proc/net/snmp6 2>/dev/null | grep -E 'Ip6(In|Out)TooBig|Icmp6(In|Out)PktTooBig|Ip6Frag|Ip6Reasm|Ip6InFrag' || true
        echo "--- ns $NS_VTB snmp6 ---"
        nsrun "$NS_VTB" cat /proc/net/snmp6 2>/dev/null | grep -E 'Ip6(In|Out)TooBig|Icmp6(In|Out)PktTooBig|Ip6Frag|Ip6Reasm|Ip6InFrag' || true
        echo "--- forwarding/rp_filter ---"
        nsrun "$NS_TR" sysctl net.ipv6.conf.all.forwarding net.ipv6.conf.all.rp_filter 2>/dev/null || true
        echo "--- full transit snmp6 forwarding counters ---"
        nsrun "$NS_TR" cat /proc/net/snmp6 2>/dev/null | grep -E 'Ip6InForwDatagrams|Ip6OutForwDatagrams|Ip6InAddrErrors|Ip6InDiscards|Ip6InHdrErrors|Ip6InTooBig|Ip6OutTooBig' || true
        echo "--- full vtb snmp6 receive counters ---"
        nsrun "$NS_VTB" cat /proc/net/snmp6 2>/dev/null | grep -E 'Ip6InReceives|Ip6InAddrErrors|Ip6InDiscards|Ip6InHdrErrors|Udp6InErrors|Ip6InDelivers|Ip6InForwDatagrams' || true
        echo "--- link counters ---"
        nsrun "$NS_VTA" ip -s link show "$VX" 2>/dev/null || true
        nsrun "$NS_VTA" ip -s link show eth1 2>/dev/null || true
        nsrun "$NS_TR" ip -s link show eth3 2>/dev/null || true
        nsrun "$NS_VTB" ip -s link show eth2 2>/dev/null || true
        echo "--- tcp mss/state ---"
        nsrun "$NS_EPA" ss -tin 2>/dev/null || true
        nsrun "$NS_VTA" ss -tin 2>/dev/null || true
        echo "--- sysctl mtu_expires ---"
        nsrun "$NS_VTA" cat /proc/sys/net/ipv6/route/mtu_expires 2>/dev/null || true
    } >"$f" 2>&1
}

ping_probe()
{
    local from=$1 dst=$2 payload=$3 tag=$4
    local out rc
    out=$(nsrun "$from" ping -6 -M 'do' -c 1 -W 2 -s "$payload" "$dst" 2>&1)
    rc=$?
    printf '%s\t%s\t%s\t%s\n' "$tag" "$payload" "$rc" "$(printf '%s' "$out" | tr '\n' ' ')" >>"$RESULTS"
    if [ "$rc" -eq 0 ]; then
        note "ping $tag payload=$payload: OK"
    else
        note "ping $tag payload=$payload: rc=$rc $(printf '%s' "$out" | tr '\n' ' ' | cut -c1-180)"
    fi
}

run_sizes()
{
    local payload from dst label
    note "size probes start: payloads=$PAYLOADS"
    start_core_captures
    # Warm neighbour state in both directions; a cold NDP exchange must not be
    # mistaken for an MTU failure.
    ping_probe "$NS_EPA" "$TARGET_EPB" 56 "warmup-A-B"
    if [ "$REVERSE" = "1" ]; then
        ping_probe "$NS_EPB" "$TARGET_EPA" 56 "warmup-B-A"
    fi
    snapshot_state "sizes-before"
    for payload in ${PAYLOADS//,/ }; do
        ping_probe "$NS_EPA" "$TARGET_EPB" "$payload" "forwarded-A-B"
    done
    snapshot_state "sizes-after-forwarded"
    # VTEP-local source: distinguishes local socket PMTUD from forwarded traffic.
    for payload in ${PAYLOADS//,/ }; do
        ping_probe "$NS_VTA" "$TARGET_EPB" "$payload" "local-VTEP-A-B"
    done
    snapshot_state "sizes-after-local"
    if [ "$REVERSE" = "1" ]; then
        for payload in ${PAYLOADS//,/ }; do
            ping_probe "$NS_EPB" "$TARGET_EPA" "$payload" "forwarded-B-A"
        done
        snapshot_state "sizes-after-forwarded-reverse"
        for payload in ${PAYLOADS//,/ }; do
            ping_probe "$NS_VTB" "$TARGET_EPA" "$payload" "local-VTEP-B-A"
        done
        snapshot_state "sizes-after-local-reverse"
    fi
    stop_captures
    capture_text
}

run_tcp()
{
    local log="$EVIDENCE_DIR/iperf3-tcp.json" err="$EVIDENCE_DIR/iperf3-tcp.err"
    note "TCP probe start (${TCP_SECONDS}s)"
    start_core_captures
    snapshot_state "tcp-before"
    nsrun "$NS_EPB" iperf3 -s -1 --logfile "$EVIDENCE_DIR/iperf3-server.log" >/dev/null 2>&1 &
    SERVER_PIDS+=("$!")
    sleep 0.7
    ( timeout "$((TCP_SECONDS + 8))" ip netns exec "$NS_EPA" \
        iperf3 -c "$TARGET_EPB" -t "$TCP_SECONDS" -J --logfile "$log" >"$err" 2>&1 ) &
    local client=$!
    sleep 1.5
    {
        echo "--- ep-a ss during TCP ---"
        nsrun "$NS_EPA" ss -tin 2>/dev/null || true
        echo "--- vtep-a ss during TCP ---"
        nsrun "$NS_VTA" ss -tin 2>/dev/null || true
        echo "--- ep-b ss during TCP ---"
        nsrun "$NS_EPB" ss -tin 2>/dev/null || true
    } >"$EVIDENCE_DIR/ss-tcp.txt" 2>&1
    if wait "$client"; then
        ok "TCP forwarded ep-a -> ep-b completed"
    else
        bad "TCP forwarded ep-a -> ep-b failed: $(tr '\n' ' ' <"$err" | cut -c1-240)"
    fi
    snapshot_state "tcp-after"
    stop_captures
    capture_text
    python3 - "$log" "$RESULTS" <<'PY' || true
import json,sys
try:
    d=json.load(open(sys.argv[1]))
    s=d['end']
    sent=s['sum_sent']
    streams=s.get('streams',[{}])
    mss=streams[0].get('sender',{}).get('mss',0) if streams else 0
    with open(sys.argv[2],'a') as f:
        f.write(f"TCP\tbytes_sent={sent['bytes']}\tbits_per_second={sent['bits_per_second']:.0f}\tretransmits={sent.get('retransmits','n/a')}\tmss={mss}\n")
except Exception as e:
    with open(sys.argv[2],'a') as f:
        f.write(f"TCP\tparse_error={e}\n")
PY
}

run_udp()
{
    local payload=$1 log="$EVIDENCE_DIR/iperf3-udp-$1.json" err="$EVIDENCE_DIR/iperf3-udp-$1.err"
    note "UDP probe start payload=$payload"
    start_core_captures
    nsrun "$NS_EPB" iperf3 -s -1 --logfile "$EVIDENCE_DIR/iperf3-udp-server.log" >/dev/null 2>&1 &
    SERVER_PIDS+=("$!")
    sleep 0.7
    if timeout 12 ip netns exec "$NS_EPA" \
        iperf3 -u -c "$TARGET_EPB" -b 5M -l "$payload" -t 2 -J --logfile "$log" >"$err" 2>&1; then
        ok "UDP forwarded ep-a -> ep-b completed (payload $payload)"
    else
        bad "UDP forwarded ep-a -> ep-b failed (payload $payload): $(tr '\n' ' ' <"$err" | cut -c1-200)"
    fi
    stop_captures
    capture_text
    python3 - "$log" "$RESULTS" <<'PY' || true
import json,sys
try:
    d=json.load(open(sys.argv[1]))['end']
    with open(sys.argv[2],'a') as f:
        f.write(f"UDP\tpayload={sys.argv[1].rsplit('-',1)[-1].split('.')[0]}\tbytes={d['sum']['bytes']}\tlost={d['sum']['lost_packets']}\tpackets={d['sum']['packets']}\n")
except Exception as e:
    with open(sys.argv[2],'a') as f:
        f.write(f"UDP\tparse_error={e}\n")
PY
}

run_change()
{
    local log="$EVIDENCE_DIR/iperf3-change.json" err="$EVIDENCE_DIR/iperf3-change.err"
    note "PMTU change during established TCP flow"
    start_core_captures
    nsrun "$NS_EPB" iperf3 -s -1 --logfile "$EVIDENCE_DIR/iperf3-change-server.log" >/dev/null 2>&1 &
    SERVER_PIDS+=("$!")
    sleep 0.7
    ( timeout 25 ip netns exec "$NS_EPA" iperf3 -c "$TARGET_EPB" -t 12 -J --logfile "$log" >"$err" 2>&1 ) &
    local client=$!
    sleep 3
    note "changing transit A->B egress MTU from $AB_MTU to $CHANGE_MTU"
    set_mtu "$NS_TR" eth3 "$CHANGE_MTU"
    snapshot_state "change-reduced"
    sleep 4
    note "restoring transit A->B egress MTU to $AB_MTU"
    set_mtu "$NS_TR" eth3 "$AB_MTU"
    snapshot_state "change-restored"
    wait "$client" || true
    snapshot_state "change-after"
    stop_captures
    capture_text
    python3 - "$log" "$RESULTS" <<'PY' || true
import json,sys
try:
    d=json.load(open(sys.argv[1]))['end']
    s=d['sum_sent']
    with open(sys.argv[2],'a') as f:
        f.write(f"TCP-CHANGE\tbytes={s['bytes']}\tretransmits={s.get('retransmits','n/a')}\tbits_per_second={s['bits_per_second']:.0f}\n")
except Exception as e:
    with open(sys.argv[2],'a') as f:
        f.write(f"TCP-CHANGE\tparse_error={e}\n")
PY
}

run_recovery()
{
    note "PMTU reduction, increase and recovery (mtu_expires=${MTU_EXPIRES:-unset})"
    start_core_captures
    # Populate a reduced estimate, then increase the path.
    set_mtu "$NS_TR" eth3 "$RECOVERY_LOW"
    snapshot_state "recovery-reduced-before"
    ping_probe "$NS_EPA" "$TARGET_EPB" 1382 "recovery-reduced-large"
    snapshot_state "recovery-reduced-after"
    set_mtu "$NS_TR" eth3 "$RECOVERY_HIGH"
    snapshot_state "recovery-increased-immediate"
    ping_probe "$NS_EPA" "$TARGET_EPB" 1382 "recovery-increased-immediate"
    if [ -n "$MTU_EXPIRES" ]; then
        sleep "$((MTU_EXPIRES + 2))"
        snapshot_state "recovery-after-timer"
        ping_probe "$NS_EPA" "$TARGET_EPB" 1382 "recovery-after-timer"
    fi
    stop_captures
    capture_text
}

record_topology()
{
    {
        local ns i
        for ns in "${ALL_NS[@]}"; do
            echo "=== $ns links ==="
            nsrun "$ns" ip -d link show
            echo "=== $ns addrs ==="
            nsrun "$ns" ip addr show
            echo "=== $ns routes ==="
            nsrun "$ns" ip route show table all
            nsrun "$ns" ip -6 route show table all
        done
    } >"$EVIDENCE_DIR/topology.txt" 2>&1
}

main()
{
    preflight
    setup_topology
    if [ "$UNDERLAY" = "v6" ]; then configure_underlay_v6; else configure_underlay_v4; fi
    if [ "$MODE" = "routed" ]; then create_vxlan_routed; else create_vxlan_bridged; fi
    for ns in "$NS_EPA" "$NS_EPB"; do
        nsrun "$ns" ip link set eth0 mtu "$ENDPOINT_MTU" 2>/dev/null || true
    done
    for ns in "$NS_VTA" "$NS_VTB"; do
        for i in eth1 eth2; do nsrun "$ns" ip link set "$i" mtu 1500 || die "cannot set VTEP underlay MTU"; done
    done
    configure_offload
    configure_ptb_suppression
    configure_mtu_timer
    record_topology
    sleep 1
    snapshot_state "baseline"
    if [[ ",$TESTS," == *",sizes,"* ]]; then run_sizes; fi
    if [[ ",$TESTS," == *",tcp,"* ]]; then run_tcp; fi
    if [[ ",$TESTS," == *",udp,"* ]]; then run_udp "$UDP_PAYLOAD"; fi
    if [[ ",$TESTS," == *",change,"* ]]; then run_change; fi
    if [[ ",$TESTS," == *",recovery,"* ]]; then run_recovery; fi
    {
        echo "mode=$MODE underlay=$UNDERLAY ab_mtu=$AB_MTU ba_mtu=$BA_MTU vxlan_mtu=$VXLAN_MTU endpoint_mtu=$ENDPOINT_MTU"
        echo "pass=$PASS fail=$FAIL skip=$SKIP"
        echo "results=$RESULTS"
        echo "captures=$EVIDENCE_DIR/captures"
    } >"$EVIDENCE_DIR/summary.txt"
    printf 'SUMMARY: pass=%s fail=%s skip=%s\n' "$PASS" "$FAIL" "$SKIP"
    exit 0
}

main
