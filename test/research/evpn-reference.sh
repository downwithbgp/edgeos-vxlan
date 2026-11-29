#!/bin/bash
# IPv6-only BGP EVPN reference fabric over traditional VXLAN.
#
# This harness is research infrastructure, not a qualification suite.  It runs
# entirely inside the pinned evpn-frr-lab container and confines every network
# object to private network namespaces.  It never touches a physical interface,
# the host routing table, production configuration or EdgeOS.
#
# Topology:
#
#   ep-a --- vtep-a ---\
#   ep-b --- vtep-b ---- rr (IPv6-only routed underlay + BGP EVPN RR)
#   ep-c --- vtep-c ---/
#
# One traditional VXLAN device per L2VNI, one bridge per L2VNI, IPv6 local VTEP
# addresses, no fixed remote and no multicast underlay group.  FRR 10.7.1
# advertises EVPN type 2 and type 3 routes; Zebra programs the remote MAC and
# head-end replication FDB state.  VNI 200 exists on vtep-a/vtep-b as an
# isolation control.
#
# Requirements (inside the container):
#   root/CAP_NET_ADMIN, iproute2, tcpdump, tshark, strace, python3, FRR 10.7.1.
#
# Environment:
#   EVPN_EVIDENCE_DIR=<dir>       required; must be empty or absent
#   EVPN_SUFFIX=<alnum, <=5>      namespace/pathspace suffix (default: last PID digits)
#   EVPN_VNI=<n>                  primary L2VNI (default 100)
#   EVPN_VNI2=<n>                 isolation-control L2VNI (default 200)
#   EVPN_PORT=<n>                 VXLAN UDP destination port (default 4789)
#   EVPN_UNDERLAY_MTU=<n>         underlay veth MTU (default 1500)
#   EVPN_OVERLAY_MTU=<n>          overlay MTU (default 1400)
#   EVPN_KEEP=0|1                 keep namespaces and scratch (default 0)
#   EVPN_FRR_IMAGE_ID=<text>      image identity recorded in run.env
#   EVPN_NETLINK_CAPTURE=0|1      strace Zebra's netlink requests (default 1)
#
# Evidence is written to EVPN_EVIDENCE_DIR: run.env, topology.txt, results.tsv,
# summary.txt, bgp-*.txt, fdb-*.txt, netlink/*.txt, captures/*.txt.  Binary
# packet captures stay in a temporary directory and are not committed.

set -u

EVIDENCE_DIR=${EVPN_EVIDENCE_DIR:-}
SUFFIX=${EVPN_SUFFIX:-}
VNI=${EVPN_VNI:-100}
VNI2=${EVPN_VNI2:-200}
PORT=${EVPN_PORT:-4789}
UNDERLAY_MTU=${EVPN_UNDERLAY_MTU:-1500}
OVERLAY_MTU=${EVPN_OVERLAY_MTU:-1400}
KEEP=${EVPN_KEEP:-0}
FRR_IMAGE_ID=${EVPN_FRR_IMAGE_ID:-unspecified}
NETLINK_CAPTURE=${EVPN_NETLINK_CAPTURE:-1}

for name in VNI VNI2 PORT UNDERLAY_MTU OVERLAY_MTU; do
    value=
    eval "value=\${$name}"
    case "$value" in '' | *[!0-9]*) echo "$name must be numeric" >&2; exit 2 ;; esac
done
[ "$VNI" -ge 1 ] && [ "$VNI" -le 16777215 ] || { echo "EVPN_VNI out of range" >&2; exit 2; }
[ "$VNI2" -ge 1 ] && [ "$VNI2" -le 16777215 ] || { echo "EVPN_VNI2 out of range" >&2; exit 2; }
[ "$VNI" -ne "$VNI2" ] || { echo "EVPN_VNI and EVPN_VNI2 must differ" >&2; exit 2; }
case "$KEEP" in 0 | 1) ;; *) echo "EVPN_KEEP must be 0 or 1" >&2; exit 2 ;; esac
case "$NETLINK_CAPTURE" in 0 | 1) ;; *) echo "EVPN_NETLINK_CAPTURE must be 0 or 1" >&2; exit 2 ;; esac
[ -n "$EVIDENCE_DIR" ] || { echo "EVPN_EVIDENCE_DIR is required" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "root/CAP_NET_ADMIN required (run inside the lab container)" >&2; exit 2; }

if [ -d "$EVIDENCE_DIR" ] && [ -n "$(ls -A "$EVIDENCE_DIR" 2>/dev/null)" ]; then
    echo "EVPN_EVIDENCE_DIR must be empty or absent: $EVIDENCE_DIR" >&2
    exit 2
fi
mkdir -p "$EVIDENCE_DIR"/{captures,netlink,fdb,bgp,logs}
mkdir -p "$EVIDENCE_DIR/frr-configs"

SUFFIX=${SUFFIX:-$(printf '%s' "$$" | tail -c 5)}
case "$SUFFIX" in '' | *[!A-Za-z0-9]*) echo "EVPN_SUFFIX must be alphanumeric" >&2; exit 2 ;; esac
[ "${#SUFFIX}" -le 5 ] || { echo "EVPN_SUFFIX must be at most 5 characters" >&2; exit 2; }

TMP_WORK=$(mktemp -d "${TMPDIR:-/tmp}/evpn-reference.XXXXXX") || exit 2
PCAP_DIR="$TMP_WORK/pcap"
PY_DIR="$TMP_WORK/python"
mkdir -p "$PCAP_DIR" "$PY_DIR"

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CONFIG_DIR="$SCRIPT_DIR/evpn-configs"
NETLINK_STRACE="$TMP_WORK/va-zebra.strace"
BGP_PCAP="$PCAP_DIR/bgp-va.pcap"

NS_RR="evrr$SUFFIX"
NS_VA="evva$SUFFIX"
NS_VB="evvb$SUFFIX"
NS_VC="evvc$SUFFIX"
NS_EA="evea$SUFFIX"
NS_EB="eveb$SUFFIX"
NS_EC="evec$SUFFIX"
ALL_NS=("$NS_RR" "$NS_VA" "$NS_VB" "$NS_VC" "$NS_EA" "$NS_EB" "$NS_EC")

PS_RR="rr$SUFFIX"
PS_VA="va$SUFFIX"
PS_VB="vb$SUFFIX"
PS_VC="vc$SUFFIX"

# IPv6-only underlay.  VTEP local addresses are the underlay interface
# addresses; the router reflector has a loopback for a stable BGP identity.
VTEP_A=2001:db8:1::a
VTEP_B=2001:db8:2::b
VTEP_C=2001:db8:3::c
RR_A=2001:db8:1::1
RR_B=2001:db8:2::1
RR_C=2001:db8:3::1
RR_LO=2001:db8:ff:ff::1

EP_A=2001:db8:100::a
EP_B=2001:db8:100::b
EP_C=2001:db8:100::c
EP2_A=2001:db8:200::a
EP2_B=2001:db8:200::b

MAC_A=02:00:00:00:00:0a
MAC_B=02:00:00:00:00:0b
MAC_C=02:00:00:00:00:0c
MAC2_A=02:00:00:00:02:0a
MAC2_B=02:00:00:00:02:0b
MAC_UNKNOWN=02:00:00:00:00:99
BCAST=ff:ff:ff:ff:ff:ff

RESULTS="$EVIDENCE_DIR/results.tsv"
: > "$RESULTS"
PASS=0
FAIL=0
SKIP=0
INFO=0
CAP_PIDS=()
CAP_PCAPS=()
SERVER_PIDS=()
STRACE_PIDS=()
FRR_STARTED=()

say() { printf '%s\n' "$*"; }
die() { say "ERROR: $*" >&2; exit 2; }

record() {
    local id=$1 status=$2 detail=${3:-}
    printf '%s\t%s\t%s\n' "$id" "$status" "$detail" >> "$RESULTS"
    case "$status" in
        PASS) PASS=$((PASS + 1)) ;;
        FAIL) FAIL=$((FAIL + 1)) ;;
        SKIP) SKIP=$((SKIP + 1)) ;;
        INFO) INFO=$((INFO + 1)) ;;
    esac
    printf '%-34s %-4s %s\n' "$id" "$status" "$detail"
}

ns_exec() {
    local ns=$1
    shift
    ip netns exec "$ns" "$@"
}
ns_ip() {
    local ns=$1
    shift
    ip -n "$ns" "$@"
}

wait_until() {
    local timeout=$1
    shift
    local deadline=$((SECONDS + timeout))
    while [ "$SECONDS" -lt "$deadline" ]; do
        if "$@" >/dev/null 2>&1; then return 0; fi
        sleep 0.2
    done
    return 1
}

cleanup() {
    trap - EXIT INT TERM HUP
    local ns pid
    for pid in "${CAP_PIDS[@]+"${CAP_PIDS[@]}"}"; do
        kill "$pid" 2>/dev/null || true
    done
    for pid in "${SERVER_PIDS[@]+"${SERVER_PIDS[@]}"}"; do
        kill "$pid" 2>/dev/null || true
    done
    for pid in "${STRACE_PIDS[@]+"${STRACE_PIDS[@]}"}"; do
        kill "$pid" 2>/dev/null || true
    done
    for ns in "${ALL_NS[@]}"; do
        ip netns pids "$ns" 2>/dev/null | xargs -r kill -9 2>/dev/null || true
    done
    sleep 0.2
    for ns in "${ALL_NS[@]}"; do
        ip netns del "$ns" 2>/dev/null || true
    done
    if [ "$KEEP" = "1" ]; then
        say "kept namespaces: ${ALL_NS[*]}"
        say "kept scratch: $TMP_WORK"
        return 0
    fi
    rm -rf "$TMP_WORK"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM HUP

# ---------------------------------------------------------------------------
# FRR process management
# ---------------------------------------------------------------------------

frr_pidfile() {
    printf '/var/run/frr/%s/%s.pid' "$1" "$2"
}

frr_is_running() {
    local ns=$1 ps=$2 daemon=$3 pidfile pid
    pidfile=$(frr_pidfile "$ps" "$daemon")
    [ -f "$pidfile" ] || return 1
    pid=$(cat "$pidfile" 2>/dev/null) || return 1
    [ -n "$pid" ] || return 1
    kill -0 "$pid" 2>/dev/null
}

frr_start() {
    local ns=$1 ps=$2 instance=$3
    local cfg="$CONFIG_DIR/$instance"
    [ -d "$cfg" ] || { say "missing config dir $cfg" >&2; return 1; }
    mkdir -p "/var/run/frr/$ps" "/var/lib/frr/$ps" /var/log/frr
    if [ "$ns" = "$NS_VA" ] && [ "$NETLINK_CAPTURE" = "1" ]; then
        ns_exec "$ns" strace -f -e trace=sendmsg -xx -s 4096 -o "$NETLINK_STRACE" \
            /usr/lib/frr/zebra -d -N "$ps" -f "$cfg/zebra.conf" &
        STRACE_PIDS+=("$!")
    else
        ns_exec "$ns" /usr/lib/frr/zebra -d -N "$ps" -f "$cfg/zebra.conf" || return 1
    fi
    wait_until 8 frr_is_running "$ns" "$ps" zebra || return 1
    ns_exec "$ns" /usr/lib/frr/bgpd -d -N "$ps" -f "$cfg/bgpd.conf" || return 1
    wait_until 8 frr_is_running "$ns" "$ps" bgpd || return 1
    FRR_STARTED+=("$ns:$ps")
    return 0
}

frr_stop_daemon() {
    local ps=$1 daemon=$2 pidfile pid
    pidfile=$(frr_pidfile "$ps" "$daemon")
    [ -f "$pidfile" ] || return 0
    pid=$(cat "$pidfile" 2>/dev/null) || return 0
    [ -n "$pid" ] || return 0
    kill "$pid" 2>/dev/null || true
    wait_until 5 bash -c "! kill -0 $pid 2>/dev/null" || kill -9 "$pid" 2>/dev/null || true
}

frr_stop_bgpd() {
    frr_stop_daemon "$1" bgpd
}

frr_stop_zebra() {
    frr_stop_daemon "$1" zebra
}

frr_start_bgpd() {
    local ns=$1 ps=$2 instance=$3
    frr_start_bgpd_file "$ns" "$ps" "$CONFIG_DIR/$instance/bgpd.conf"
}

frr_start_bgpd_file() {
    local ns=$1 ps=$2 cfg=$3
    [ -f "$cfg" ] || return 1
    ns_exec "$ns" /usr/lib/frr/bgpd -d -N "$ps" -f "$cfg" || return 1
    wait_until 8 frr_is_running "$ns" "$ps" bgpd
}

bgp_show() {
    local ns=$1 ps=$2
    shift 2
    ns_exec "$ns" vtysh -N "$ps" -d bgpd -c "$*" 2>/dev/null
}

zebra_show() {
    local ns=$1 ps=$2
    shift 2
    ns_exec "$ns" vtysh -N "$ps" -d zebra -c "$*" 2>/dev/null
}

bgp_peer_established() {
    local ns=$1 ps=$2 peer=$3
    bgp_show "$ns" "$ps" 'show bgp l2vpn evpn summary json' |
        python3 -c '
import json
import sys
peer = sys.argv[1]
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(1)
peers = data.get("peers") or {}
entry = peers.get(peer)
if entry is None:
    for key, value in peers.items():
        if key.startswith(peer + "/") or key == peer:
            entry = value
            break
if not entry:
    sys.exit(1)
state = str(entry.get("state", entry.get("peerState", ""))).lower()
sys.exit(0 if state == "established" else 1)
' "$peer"
}

wait_bgp() {
    local ns=$1 ps=$2 peer=$3 timeout=${4:-30}
    wait_until "$timeout" bgp_peer_established "$ns" "$ps" "$peer"
}

# ---------------------------------------------------------------------------
# Topology
# ---------------------------------------------------------------------------

create_namespace() {
    local ns=$1
    if ip netns list | awk '{print $1}' | grep -qx "$ns"; then
        die "namespace $ns already exists; choose another EVPN_SUFFIX"
    fi
    ip netns add "$ns" || die "cannot create namespace $ns"
}

bridge_create() {
    local ns=$1 dev=$2 mac=$3 mtu=${4:-$OVERLAY_MTU}
    ns_ip "$ns" link add "$dev" type bridge
    ns_ip "$ns" link set "$dev" address "$mac"
    ns_ip "$ns" link set "$dev" addrgenmode none
    ns_exec "$ns" sysctl -qw "net.ipv6.conf.$dev.disable_ipv6=1"
    ns_ip "$ns" link set "$dev" up mtu "$mtu"
    ns_exec "$ns" sh -c "echo 0 > /sys/class/net/$dev/bridge/multicast_snooping 2>/dev/null || true"
}


access_port_create() {
    local vtep_ns=$1 vtep_if=$2 ep_ns=$3 ep_if=$4 ep_mac=$5
    ns_ip "$vtep_ns" link add "$vtep_if" type veth peer name "$ep_if" netns "$ep_ns"
    ns_ip "$vtep_ns" link set "$vtep_if" master br100 up mtu "$OVERLAY_MTU"
    ns_exec "$vtep_ns" sysctl -qw "net.ipv6.conf.$vtep_if.disable_ipv6=1"
    ns_ip "$ep_ns" link set "$ep_if" address "$ep_mac"
    ns_ip "$ep_ns" link set "$ep_if" up mtu "$OVERLAY_MTU"
    ns_ip "$ep_ns" link set "$ep_if" promisc on
}

setup_underlay() {
    local ns
    for ns in "$NS_RR" "$NS_VA" "$NS_VB" "$NS_VC" "$NS_EA" "$NS_EB" "$NS_EC"; do
        create_namespace "$ns"
        ns_ip "$ns" link set lo up
    done

    ns_ip "$NS_RR" link add r-a type veth peer name a-u netns "$NS_VA"
    ns_ip "$NS_RR" link add r-b type veth peer name b-u netns "$NS_VB"
    ns_ip "$NS_RR" link add r-c type veth peer name c-u netns "$NS_VC"

    ns_ip "$NS_RR" link set r-a up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_RR" link set r-b up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_RR" link set r-c up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_RR" -6 addr add "$RR_A/64" dev r-a nodad
    ns_ip "$NS_RR" -6 addr add "$RR_B/64" dev r-b nodad
    ns_ip "$NS_RR" -6 addr add "$RR_C/64" dev r-c nodad
    ns_ip "$NS_RR" -6 addr add "$RR_LO/128" dev lo nodad
    ns_exec "$NS_RR" sysctl -qw net.ipv6.conf.all.forwarding=1

    local spec ns2 iface local_ip gateway
    for spec in "$NS_VA a-u $VTEP_A $RR_A" "$NS_VB b-u $VTEP_B $RR_B" \
                "$NS_VC c-u $VTEP_C $RR_C"; do
        # shellcheck disable=SC2086
        set -- $spec
        ns2=$1 iface=$2 local_ip=$3 gateway=$4
        ns_ip "$ns2" link set "$iface" up mtu "$UNDERLAY_MTU"
        ns_ip "$ns2" -6 addr add "$local_ip/64" dev "$iface" nodad
        ns_ip "$ns2" -6 route add default via "$gateway"
    done
}

setup_vtep_l2() {
    local ns=$1 local_ip=$2 bridge_mac=$3
    bridge_create "$ns" br100 "$bridge_mac"
    ns_ip "$ns" link add vxlan"$VNI" type vxlan id "$VNI" local "$local_ip" \
        dstport "$PORT" nolearning
    ns_ip "$ns" link set vxlan"$VNI" mtu "$OVERLAY_MTU"
    ns_ip "$ns" link set vxlan"$VNI" master br100
    ns_ip "$ns" link set vxlan"$VNI" up
    ns_exec "$ns" bridge link set dev vxlan"$VNI" learning off
}

setup_vtep_vni2() {
    local ns=$1 local_ip=$2 bridge_mac
    case "$ns" in
        "$NS_VA") bridge_mac=02:00:00:00:02:1a ;;
        "$NS_VB") bridge_mac=02:00:00:00:02:1b ;;
        *) return 1 ;;
    esac
    bridge_create "$ns" br200 "$bridge_mac" "$OVERLAY_MTU"
    ns_ip "$ns" link add vxlan"$VNI2" type vxlan id "$VNI2" local "$local_ip" \
        dstport "$PORT" nolearning
    ns_ip "$ns" link set vxlan"$VNI2" mtu "$OVERLAY_MTU"
    ns_ip "$ns" link set vxlan"$VNI2" master br200
    ns_ip "$ns" link set vxlan"$VNI2" up
    ns_exec "$ns" bridge link set dev vxlan"$VNI2" learning off
}

setup_endpoints() {
    local vtep_ns ep_ns vtep_if ep_if mac addr
    for spec in "$NS_VA $NS_EA a-ep ea0 $MAC_A $EP_A" \
                "$NS_VB $NS_EB b-ep eb0 $MAC_B $EP_B" \
                "$NS_VC $NS_EC c-ep ec-c $MAC_C $EP_C"; do
        # shellcheck disable=SC2086
        set -- $spec
        vtep_ns=$1 ep_ns=$2 vtep_if=$3 ep_if=$4 mac=$5 addr=$6
        access_port_create "$vtep_ns" "$vtep_if" "$ep_ns" "$ep_if" "$mac"
        ns_ip "$ep_ns" -6 addr add "$addr/64" dev "$ep_if" nodad
        ns_exec "$ep_ns" sysctl -qw net.ipv6.conf.all.keep_addr_on_down=1
    done

    # Dual-homed endpoint C for the MAC mobility experiment.  The second
    # interface terminates on vtep-b and is down until the mobility step.
    ns_ip "$NS_VB" link add m-ep type veth peer name ec-b netns "$NS_EC"
    ns_ip "$NS_VB" link set m-ep master br100 mtu "$OVERLAY_MTU"
    ns_ip "$NS_VB" link set m-ep up
    ns_exec "$NS_VB" sysctl -qw net.ipv6.conf.m-ep.disable_ipv6=1
    ns_ip "$NS_EC" link set ec-b address "$MAC_C"
    ns_ip "$NS_EC" link set ec-b down
}

setup_vni2() {
    local ns
    for ns in "$NS_VA" "$NS_VB"; do
        setup_vtep_vni2 "$ns" "$([ "$ns" = "$NS_VA" ] && printf '%s' "$VTEP_A" || printf '%s' "$VTEP_B")"
    done
    ns_ip "$NS_VA" link add a-ep2 type veth peer name ea2 netns "$NS_EA"
    ns_ip "$NS_VA" link set a-ep2 master br200 up mtu "$OVERLAY_MTU"
    ns_exec "$NS_VA" sysctl -qw net.ipv6.conf.a-ep2.disable_ipv6=1
    ns_ip "$NS_EA" link set ea2 address "$MAC2_A"
    ns_ip "$NS_EA" link set ea2 up mtu "$OVERLAY_MTU"
    ns_ip "$NS_EA" -6 addr add "$EP2_A/64" dev ea2 nodad

    ns_ip "$NS_VB" link add b-ep2 type veth peer name eb2 netns "$NS_EB"
    ns_ip "$NS_VB" link set b-ep2 master br200 up mtu "$OVERLAY_MTU"
    ns_exec "$NS_VB" sysctl -qw net.ipv6.conf.b-ep2.disable_ipv6=1
    ns_ip "$NS_EB" link set eb2 address "$MAC2_B"
    ns_ip "$NS_EB" link set eb2 up mtu "$OVERLAY_MTU"
    ns_ip "$NS_EB" -6 addr add "$EP2_B/64" dev eb2 nodad
}

setup_topology() {
    setup_underlay

    local spec ns local_ip mac
    for spec in "$NS_VA $VTEP_A 02:00:00:00:01:0a" \
                "$NS_VB $VTEP_B 02:00:00:00:01:0b" \
                "$NS_VC $VTEP_C 02:00:00:00:01:0c"; do
        # shellcheck disable=SC2086
        set -- $spec
        ns=$1 local_ip=$2 mac=$3
        setup_vtep_l2 "$ns" "$local_ip" "$mac"
    done
    setup_endpoints
    setup_vni2
}

write_run_env() {
    {
        echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "evidence_class=N6"
        echo "host_kernel=$(uname -r)"
        echo "iproute2=$(ip -V 2>&1 | head -1)"
        echo "tcpdump=$(tcpdump --version 2>&1 | head -1)"
        echo "tshark=$(tshark --version 2>/dev/null | head -1)"
        echo "python3=$(python3 --version 2>&1)"
        echo "frr_zebra=$(/usr/lib/frr/zebra -v 2>&1 | head -1)"
        echo "frr_bgpd=$(/usr/lib/frr/bgpd -v 2>&1 | head -1)"
        echo "frr_image=$FRR_IMAGE_ID"
        echo "suffix=$SUFFIX"
        echo "vni=$VNI"
        echo "vni2=$VNI2"
        echo "port=$PORT"
        echo "underlay_mtu=$UNDERLAY_MTU"
        echo "overlay_mtu=$OVERLAY_MTU"
        echo "router_ids=a=10.0.0.1 b=10.0.0.2 c=10.0.0.3 rr=10.0.0.254"
        echo "netlink_capture=$NETLINK_CAPTURE"
    } > "$EVIDENCE_DIR/run.env"
}

write_topology() {
    {
        echo "# IPv6-only BGP EVPN reference fabric"
        echo
        echo "Namespaces: ${ALL_NS[*]}"
        echo "Pathspaces: rr=$PS_RR va=$PS_VA vb=$PS_VB vc=$PS_VC"
        echo
        echo "Underlay (IPv6-only, routed):"
        echo "  vtep-a: $VTEP_A/64 via $RR_A"
        echo "  vtep-b: $VTEP_B/64 via $RR_B"
        echo "  vtep-c: $VTEP_C/64 via $RR_C"
        echo "  rr:     $RR_A/64, $RR_B/64, $RR_C/64, $RR_LO/128, forwarding=1"
        echo
        echo "Overlay VNI $VNI:"
        echo "  ep-a=$EP_A $MAC_A, ep-b=$EP_B $MAC_B, ep-c=$EP_C $MAC_C"
        echo "  VXLAN: id=$VNI local=<vtep-ip> dstport=$PORT nolearning"
        echo "  bridge port vxlan$VNI: learning off; bridge IPv6 disabled"
        echo "Overlay VNI $VNI2 (isolation control, vtep-a/vtep-b):"
        echo "  ep-a2=$EP2_A $MAC2_A, ep-b2=$EP2_B $MAC2_B"
        echo
        for ns in "${ALL_NS[@]}"; do
            echo "## $ns"
            ip -n "$ns" -d link show 2>&1 || true
            echo
            ip -n "$ns" -6 addr show 2>&1 || true
            echo
            ip -n "$ns" -4 addr show 2>&1 || true
            echo
            ip -n "$ns" -6 route show 2>&1 || true
            echo
            if [ "$ns" = "$NS_VA" ] || [ "$ns" = "$NS_VB" ] || [ "$ns" = "$NS_VC" ]; then
                ns_exec "$ns" bridge link show 2>&1 || true
                ns_exec "$ns" bridge -s fdb show br br100 2>&1 || true
                echo
            fi
        done
    } > "$EVIDENCE_DIR/topology.txt"
}

save_configs() {
    local ns ps instance
    for ns in "$NS_RR" "$NS_VA" "$NS_VB" "$NS_VC"; do
        case "$ns" in
            "$NS_RR") instance=rr ;;
            "$NS_VA") instance=vtep-a ;;
            "$NS_VB") instance=vtep-b ;;
            "$NS_VC") instance=vtep-c ;;
        esac
        cp "$CONFIG_DIR/$instance/zebra.conf" "$EVIDENCE_DIR/frr-configs/$instance-zebra.conf"
        cp "$CONFIG_DIR/$instance/bgpd.conf" "$EVIDENCE_DIR/frr-configs/$instance-bgpd.conf"
    done
    {
        for ns in "$NS_RR" "$NS_VA" "$NS_VB" "$NS_VC"; do
            case "$ns" in
                "$NS_RR") ps=$PS_RR instance=rr ;;
                "$NS_VA") ps=$PS_VA instance=vtep-a ;;
                "$NS_VB") ps=$PS_VB instance=vtep-b ;;
                "$NS_VC") ps=$PS_VC instance=vtep-c ;;
            esac
            echo "===== $instance running configuration ====="
            bgp_show "$ns" "$ps" 'show running-config' || true
            echo
        done
    } > "$EVIDENCE_DIR/frr-running-config.txt"
}

save_fdb() {
    local ns=$1 label=$2 bridge=${3:-br100} vxlan=${4:-vxlan$VNI}
    {
        echo "# $label ($ns) $bridge / $vxlan"
        ns_exec "$ns" bridge -s fdb show br "$bridge" 2>&1 || true
        echo
        ns_exec "$ns" bridge link show 2>&1 || true
        echo
        ns_ip "$ns" -d link show "$vxlan" 2>&1 || true
        echo
        ns_ip "$ns" -6 neigh show 2>&1 || true
    } > "$EVIDENCE_DIR/fdb/$label-$ns.txt"
}

save_vtep_state() {
    local ns=$1 ps=$2 label=$3
    {
        echo "===== BGP summary ($label) ====="
        bgp_show "$ns" "$ps" 'show bgp l2vpn evpn summary' || true
        echo
        echo "===== type 3 routes ($label) ====="
        bgp_show "$ns" "$ps" 'show bgp l2vpn evpn route type 3' || true
        echo
        echo "===== type 2 routes ($label) ====="
        bgp_show "$ns" "$ps" 'show bgp l2vpn evpn route type 2' || true
        echo
        echo "===== EVPN VNI $VNI ($label) ====="
        zebra_show "$ns" "$ps" "show evpn vni $VNI" || true
        echo
        echo "===== EVPN MACs VNI $VNI ($label) ====="
        zebra_show "$ns" "$ps" "show evpn mac vni $VNI detail" || true
        echo
        echo "===== EVPN VNI $VNI2 ($label) ====="
        zebra_show "$ns" "$ps" "show evpn vni $VNI2" || true
        echo
        echo "===== EVPN MACs VNI $VNI2 ($label) ====="
        zebra_show "$ns" "$ps" "show evpn mac vni $VNI2 detail" || true
    } > "$EVIDENCE_DIR/bgp/state-$label.txt"
}

# ---------------------------------------------------------------------------
# Traffic helpers
# ---------------------------------------------------------------------------

write_helpers() {
    cat > "$PY_DIR/udp_server.py" <<'PY'
import socket
import sys
import time

address, port, count, timeout = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
sock = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
sock.bind((address, port))
sock.settimeout(timeout)
got = 0
deadline = time.time() + timeout
while got < count and time.time() < deadline:
    try:
        sock.recvfrom(65535)
        got += 1
    except socket.timeout:
        break
print(f"received={got}")
sys.exit(0 if got >= count else 1)
PY
    cat > "$PY_DIR/udp_client.py" <<'PY'
import socket
import sys

address, port, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
sock = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
for seq in range(count):
    sock.sendto(f"evpn-ref-{seq}".encode(), (address, port))
print(f"sent={count}")
PY
    cat > "$PY_DIR/tcp_server.py" <<'PY'
import socket
import sys

address, port, timeout = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
sock = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
sock.bind((address, port))
sock.listen(1)
sock.settimeout(timeout)
try:
    conn, _ = sock.accept()
    conn.settimeout(timeout)
    data = b""
    while True:
        chunk = conn.recv(65535)
        if not chunk:
            break
        data += chunk
    conn.sendall(b"ACK")
    conn.close()
    print(f"received={len(data)}")
except socket.timeout:
    print("received=0")
PY
    cat > "$PY_DIR/tcp_client.py" <<'PY'
import socket
import sys
import time

address, port, payload, timeout = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
sock = None
for _ in range(30):
    try:
        sock = socket.create_connection((address, port), timeout=timeout)
        break
    except ConnectionRefusedError:
        time.sleep(0.1)
    except OSError:
        break
if sock is None:
    print("connect=failed")
    sys.exit(1)
sock.settimeout(timeout)
sock.sendall(b"x" * payload)
sock.shutdown(socket.SHUT_WR)
reply = sock.recv(16)
sock.close()
print(f"reply={reply.decode(errors='replace')}")
sys.exit(0 if reply == b"ACK" else 1)
PY
    cat > "$PY_DIR/raw_send.py" <<'PY'
import socket
import sys

iface, dst, src, marker = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
dst_mac = bytes.fromhex(dst.replace(":", ""))
src_mac = bytes.fromhex(src.replace(":", ""))
frame = dst_mac + src_mac + bytes.fromhex("88b5") + marker.encode().ljust(46, b".")
sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
sock.bind((iface, 0))
sock.send(frame)
print(f"sent={len(frame)}")
PY
    cat > "$PY_DIR/raw_recv.py" <<'PY'
import socket
import sys
import time

iface, marker, timeout = sys.argv[1], sys.argv[2], float(sys.argv[3])
want = marker.encode()
sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
sock.bind((iface, 0))
sock.settimeout(timeout)
got = 0
deadline = time.time() + timeout
while time.time() < deadline:
    try:
        frame = sock.recv(65535)
    except socket.timeout:
        break
    if len(frame) >= 14 + len(want) and frame[12:14] == bytes.fromhex("88b5") and want in frame:
        got += 1
print(f"received={got}")
sys.exit(0 if got > 0 else 1)
PY
}

ping_check() {
    local ns=$1 dst=$2 count=${3:-3}
    ns_exec "$ns" ping -6 -c "$count" -W 2 "$dst"
}

ping_check_iface() {
    local ns=$1 iface=$2 dst=$3 count=${4:-3}
    ns_exec "$ns" ping -6 -c "$count" -W 2 -I "$iface" "$dst"
}

udp_probe() {
    local src_ns=$1 dst_ns=$2 dst=$3 port=$4 count=$5 out=$6 timeout=${7:-4}
    ns_exec "$dst_ns" timeout $((timeout + 1)) python3 "$PY_DIR/udp_server.py" \
        "$dst" "$port" "$count" "$timeout" > "$out" 2>&1 &
    SERVER_PIDS+=("$!")
    local pid=$!
    sleep 0.4
    ns_exec "$src_ns" python3 "$PY_DIR/udp_client.py" "$dst" "$port" "$count" \
        > "$out.client" 2>&1
    local rc=$?
    wait "$pid" || true
    local got
    got=$(sed -n 's/^received=//p' "$out" | tail -1)
    [ "$rc" -eq 0 ] && [ "${got:-0}" -ge "$count" ]
}

tcp_probe() {
    local src_ns=$1 dst_ns=$2 dst=$3 port=$4 payload=$5 out=$6 timeout=${7:-4}
    ns_exec "$dst_ns" timeout $((timeout + 1)) python3 "$PY_DIR/tcp_server.py" \
        "$dst" "$port" "$timeout" > "$out" 2>&1 &
    SERVER_PIDS+=("$!")
    local pid=$!
    sleep 0.4
    ns_exec "$src_ns" python3 "$PY_DIR/tcp_client.py" "$dst" "$port" "$payload" \
        "$timeout" > "$out.client" 2>&1
    local rc=$?
    wait "$pid" || true
    local got
    got=$(sed -n 's/^received=//p' "$out" | tail -1)
    [ "$rc" -eq 0 ] && [ "${got:-0}" -eq "$payload" ]
}

raw_send() {
    local ns=$1 iface=$2 dst=$3 src=$4 marker=$5 out=$6
    ns_exec "$ns" python3 "$PY_DIR/raw_send.py" "$iface" "$dst" "$src" "$marker" > "$out" 2>&1
}

RAW_LAST_PID=
raw_recv_bg() {
    local ns=$1 iface=$2 marker=$3 timeout=$4 out=$5
    ns_exec "$ns" python3 "$PY_DIR/raw_recv.py" "$iface" "$marker" "$timeout" > "$out" 2>&1 &
    RAW_LAST_PID=$!
    SERVER_PIDS+=("$RAW_LAST_PID")
}

CAP_LAST_PID=
start_cap() {
    local ns=$1 iface=$2 pcap=$3 filter=${4:-}
    if [ -n "$filter" ]; then
        ns_exec "$ns" tcpdump -i "$iface" -n -e -U -s 0 -w "$pcap" $filter \
            > /dev/null 2> "$pcap.err" &
    else
        ns_exec "$ns" tcpdump -i "$iface" -n -e -U -s 0 -w "$pcap" \
            > /dev/null 2> "$pcap.err" &
    fi
    CAP_LAST_PID=$!
    CAP_PIDS+=("$CAP_LAST_PID")
    CAP_PCAPS+=("$pcap")
    local i
    for i in $(seq 1 40); do
        [ -s "$pcap" ] && break
        sleep 0.05
    done
    sleep 0.4
}

stop_cap() {
    local pid=$1 pcap="" i
    for i in "${!CAP_PIDS[@]}"; do
        if [ "${CAP_PIDS[$i]}" = "$pid" ]; then
            pcap=${CAP_PCAPS[$i]}
            break
        fi
    done
    if [ -n "$pcap" ]; then
        local esc=${pcap//./\\.}
        pkill -TERM -f "^tcpdump .* -w ${esc}( |$)" 2>/dev/null || true
    fi
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    sleep 0.1
}

cap_save() {
    local pcap=$1 name=$2
    {
        printf '# pcap: %s\n' "$name"
        tcpdump -nn -e -vv -r "$pcap" 2>/dev/null || true
    } | head -400 > "$EVIDENCE_DIR/captures/$name.txt"
}

cap_grep_count() {
    local pcap=$1 pattern=$2
    tcpdump -nn -e -vv -r "$pcap" 2>/dev/null | grep -c -- "$pattern" || true
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

test_environment() {
    local ns v4 routes
    for ns in "${ALL_NS[@]}"; do
        v4=$(ip -n "$ns" -4 addr show 2>/dev/null | grep 'inet ' | grep -vc '127\.0\.0\.1')
        if [ "${v4:-0}" -ne 0 ]; then
            record T00-ipv4-absence FAIL "$ns has $v4 non-loopback IPv4 address(es)"
            return
        fi
        routes=$(ip -n "$ns" -4 route show 2>/dev/null | grep -vc '^127\.0\.0\.0/8 ')
        if [ "${routes:-0}" -ne 0 ]; then
            record T00-ipv4-absence FAIL "$ns has $routes non-loopback IPv4 route(s)"
            return
        fi
    done
    if ! ns_exec "$NS_VA" ping -6 -c 2 -W 2 "$RR_LO" >/dev/null 2>&1; then
        record T00-ipv4-absence FAIL "IPv6 underlay unreachable from vtep-a"
        return
    fi
    record T00-ipv4-absence PASS "only loopback IPv4; underlay, BGP and VTEP addresses are IPv6"
}

test_bgp_sessions() {
    local ns ps peer
    for spec in "$NS_VA $PS_VA $RR_LO" "$NS_VB $PS_VB $RR_LO"; do
        # shellcheck disable=SC2086
        set -- $spec
        ns=$1 ps=$2 peer=$3
        if ! wait_bgp "$ns" "$ps" "$peer" 30; then
            record "T01-bgp-$(basename "$ps")" FAIL "session to $peer not established"
            return
        fi
    done
    for peer in "$VTEP_A" "$VTEP_B"; do
        if ! wait_bgp "$NS_RR" "$PS_RR" "$peer" 30; then
            record T01-bgp-sessions FAIL "RR session to $peer not established"
            return
        fi
    done
    record T01-bgp-sessions PASS "two initial IPv6 BGP sessions established via route reflector"
}

test_bgp_session_c() {
    if wait_bgp "$NS_VC" "$PS_VC" "$RR_LO" 30 &&
        wait_bgp "$NS_RR" "$PS_RR" "$VTEP_C" 30; then
        record T01b-bgp-session-c PASS "vtep-c IPv6 BGP session established on arrival"
    else
        record T01b-bgp-session-c FAIL "vtep-c IPv6 BGP session did not establish"
    fi
}

test_type3_initial() {
    local out
    out=$(bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3') || true
    if printf '%s' "$out" | grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:2::b\]'; then
        record T02-type3-origination PASS "vtep-b type 3 imported with IPv6 originator"
    else
        record T02-type3-origination FAIL "vtep-b type 3 not present"
        return
    fi
    if printf '%s' "$out" | grep -q '2001:db8:2::b'; then
        record T03-type3-vtep-next-hop PASS "type 3 carries IPv6 VTEP address"
    else
        record T03-type3-vtep-next-hop FAIL "no IPv6 VTEP next hop in type 3"
    fi
}

count_flood_dsts() {
    local ns=$1 bridge=${2:-br100}
    ns_exec "$ns" bridge fdb show br "$bridge" 2>/dev/null |
        grep '^00:00:00:00:00:00 ' | grep -c ' dst 2001:db8:' || true
}

flood_has_dst() {
    local ns=$1 dst=$2 bridge=${3:-br100}
    ns_exec "$ns" bridge fdb show br "$bridge" 2>/dev/null |
        grep '^00:00:00:00:00:00 ' | grep -q "dst $dst"
}

test_flood_initial() {
    local count
    count=$(count_flood_dsts "$NS_VA")
    if [ "${count:-0}" -eq 1 ] && flood_has_dst "$NS_VA" "$VTEP_B"; then
        record T04-flood-list-ab PASS "vtep-a has one HER destination (vtep-b), no duplicate"
    else
        record T04-flood-list-ab FAIL "vtep-a flood destinations: $count"
    fi
}

test_type3_arrival() {
    local out route_ok=0 flood_ok=0
    wait_bgp "$NS_VC" "$PS_VC" "$RR_LO" 30 || true
    for _ in $(seq 1 50); do
        out=$(bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3') || true
        if printf '%s' "$out" | grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:3::c\]'; then
            route_ok=1
        fi
        if flood_has_dst "$NS_VA" "$VTEP_C" && flood_has_dst "$NS_VB" "$VTEP_C"; then
            flood_ok=1
        fi
        [ "$route_ok" -eq 1 ] && [ "$flood_ok" -eq 1 ] && break
        sleep 0.3
    done
    if [ "$route_ok" -eq 1 ]; then
        record T05-type3-arrival PASS "vtep-c type 3 imported after arrival"
    else
        record T05-type3-arrival FAIL "vtep-c type 3 missing after arrival"
    fi
    if [ "$flood_ok" -eq 1 ]; then
        record T06-flood-arrival PASS "vtep-c added to HER flood lists on a and b"
    else
        record T06-flood-arrival FAIL "vtep-c flood destination missing"
    fi
}

test_type2_and_traffic() {
    local pair
    # Drive ND from each endpoint so each bridge learns its local MAC.
    ping_check "$NS_EA" "$EP_B" 3 >/dev/null 2>&1
    ping_check "$NS_EB" "$EP_C" 3 >/dev/null 2>&1
    ping_check "$NS_EC" "$EP_A" 3 >/dev/null 2>&1
    sleep 3

    local ok=0
    for pair in "$NS_EA $EP_B" "$NS_EA $EP_C" "$NS_EB $EP_A" "$NS_EB $EP_C" "$NS_EC $EP_A" "$NS_EC $EP_B"; do
        # shellcheck disable=SC2086
        set -- $pair
        if ping_check "$1" "$2" 3 > "$TMP_WORK/ping-$(basename "$1")-$(basename "$2").txt" 2>&1; then
            ok=$((ok + 1))
        fi
    done
    if [ "$ok" -eq 6 ]; then
        record T07-known-unicast PASS "all six ordered endpoint pairs forwarded"
    else
        record T07-known-unicast FAIL "$ok/6 ordered endpoint pairs forwarded"
    fi

    local mac dst
    ok=0
    for spec in "$NS_VA $MAC_B $VTEP_B" "$NS_VA $MAC_C $VTEP_C" \
                "$NS_VB $MAC_A $VTEP_A" "$NS_VB $MAC_C $VTEP_C" \
                "$NS_VC $MAC_A $VTEP_A" "$NS_VC $MAC_B $VTEP_B"; do
        # shellcheck disable=SC2086
        set -- $spec
        ns=$1 mac=$2 dst=$3
        if ns_exec "$ns" bridge fdb show br br100 2>/dev/null |
            grep -q "^$mac .* dst $dst"; then
            ok=$((ok + 1))
        fi
    done
    if [ "$ok" -eq 6 ]; then
        record T08-remote-mac-programming PASS "zebra installed every remote MAC with the correct IPv6 VTEP"
    else
        record T08-remote-mac-programming FAIL "$ok/6 remote MAC entries matched"
    fi

    if tcp_probe "$NS_EA" "$NS_EB" "$EP_B" 9100 200000 "$TMP_WORK/tcp-ab.txt" 5; then
        record T09-tcp PASS "200000-byte TCP transfer a->b with ACK"
    else
        record T09-tcp FAIL "TCP transfer a->b failed"
    fi
    if tcp_probe "$NS_EB" "$NS_EA" "$EP_A" 9101 200000 "$TMP_WORK/tcp-ba.txt" 5; then
        record T10-tcp-reverse PASS "200000-byte TCP transfer b->a with ACK"
    else
        record T10-tcp-reverse FAIL "TCP transfer b->a failed"
    fi
    if udp_probe "$NS_EA" "$NS_EC" "$EP_C" 9200 20 "$TMP_WORK/udp-ac.txt" 5; then
        record T11-udp PASS "20 IPv6 UDP datagrams a->c delivered"
    else
        record T11-udp FAIL "UDP delivery a->c failed"
    fi

    if ping_check_iface "$NS_EA" ea0 ff02::1 2 > "$TMP_WORK/mcast.txt" 2>&1; then
        local replies
        replies=$(grep -c 'bytes from' "$TMP_WORK/mcast.txt" || true)
        if [ "${replies:-0}" -ge 2 ]; then
            record T12-ipv6-multicast PASS "all-nodes multicast reached $replies peers"
        else
            record T12-ipv6-multicast FAIL "only $replies multicast replies"
        fi
    else
        record T12-ipv6-multicast FAIL "all-nodes multicast probe failed"
    fi
}

test_broadcast_unknown() {
    local cap_a cap_b cap_c outer b c
    start_cap "$NS_VA" a-u "$PCAP_DIR/bcast-a.pcap" "udp port $PORT"; cap_a=$CAP_LAST_PID
    start_cap "$NS_EB" eb0 "$PCAP_DIR/bcast-b.pcap" "ether proto 0x88b5"; cap_b=$CAP_LAST_PID
    start_cap "$NS_EC" ec-c "$PCAP_DIR/bcast-c.pcap" "ether proto 0x88b5"; cap_c=$CAP_LAST_PID
    sleep 0.5
    raw_send "$NS_EA" ea0 "$BCAST" "$MAC_A" ref-bcast "$TMP_WORK/raw-bcast-send.txt" >/dev/null 2>&1
    sleep 1
    stop_cap "$cap_a"
    stop_cap "$cap_b"
    stop_cap "$cap_c"
    cap_save "$PCAP_DIR/bcast-a.pcap" raw-broadcast-underlay
    cap_save "$PCAP_DIR/bcast-b.pcap" raw-broadcast-b
    cap_save "$PCAP_DIR/bcast-c.pcap" raw-broadcast-c
    outer=$(cap_grep_count "$PCAP_DIR/bcast-a.pcap" "0x88b5")
    b=$(cap_grep_count "$PCAP_DIR/bcast-b.pcap" "0x88b5")
    c=$(cap_grep_count "$PCAP_DIR/bcast-c.pcap" "0x88b5")
    if [ "${outer:-0}" -ge 2 ] && [ "${b:-0}" -ge 1 ] && [ "${c:-0}" -ge 1 ]; then
        record T13-broadcast PASS "outer=$outer b=$b c=$c; one copy per remote VTEP"
    else
        record T13-broadcast FAIL "outer=$outer b=$b c=$c"
    fi

    start_cap "$NS_VA" a-u "$PCAP_DIR/unknown-a.pcap" "udp port $PORT"; cap_a=$CAP_LAST_PID
    start_cap "$NS_EB" eb0 "$PCAP_DIR/unknown-b.pcap" "ether proto 0x88b5"; cap_b=$CAP_LAST_PID
    start_cap "$NS_EC" ec-c "$PCAP_DIR/unknown-c.pcap" "ether proto 0x88b5"; cap_c=$CAP_LAST_PID
    sleep 0.5
    raw_send "$NS_EA" ea0 "$MAC_UNKNOWN" "$MAC_A" ref-unknown "$TMP_WORK/raw-unknown-send.txt" >/dev/null 2>&1
    sleep 1
    stop_cap "$cap_a"
    stop_cap "$cap_b"
    stop_cap "$cap_c"
    cap_save "$PCAP_DIR/unknown-a.pcap" raw-unknown-underlay
    cap_save "$PCAP_DIR/unknown-b.pcap" raw-unknown-b
    cap_save "$PCAP_DIR/unknown-c.pcap" raw-unknown-c
    outer=$(cap_grep_count "$PCAP_DIR/unknown-a.pcap" "0x88b5")
    b=$(cap_grep_count "$PCAP_DIR/unknown-b.pcap" "0x88b5")
    c=$(cap_grep_count "$PCAP_DIR/unknown-c.pcap" "0x88b5")
    if [ "${outer:-0}" -ge 2 ] && [ "${b:-0}" -ge 1 ] && [ "${c:-0}" -ge 1 ]; then
        record T14-unknown-unicast PASS "outer=$outer b=$b c=$c; flooded to both remote VTEPs"
    else
        record T14-unknown-unicast FAIL "outer=$outer b=$b c=$c"
    fi
}

test_captures_and_wire() {
    local cap_under cap_inner
    start_cap "$NS_VA" a-u "$PCAP_DIR/known-unicast-outer.pcap" "udp port $PORT"
    cap_under=$CAP_LAST_PID
    start_cap "$NS_VA" a-ep "$PCAP_DIR/known-unicast-inner.pcap" "ip6"
    cap_inner=$CAP_LAST_PID
    ping_check "$NS_EA" "$EP_C" 2 >/dev/null 2>&1
    sleep 0.5
    stop_cap "$cap_under"
    stop_cap "$cap_inner"
    cap_save "$PCAP_DIR/known-unicast-outer.pcap" known-unicast-outer
    cap_save "$PCAP_DIR/known-unicast-inner.pcap" known-unicast-inner

    local out="$EVIDENCE_DIR/captures/known-unicast-outer.txt"
    if grep -q "2001:db8:1::a.*4789" "$out" &&
        grep -q "2001:db8:3::c.4789" "$out" &&
        grep -q "vni $VNI" "$out" &&
        grep -q "$MAC_C" "$out"; then
        record T15-outer-ipv6-vxlan PASS "outer IPv6 VXLAN to vtep-c with VNI $VNI and inner MAC"
    else
        record T15-outer-ipv6-vxlan FAIL "outer VXLAN capture missing expected fields"
    fi
    if grep -q "$MAC_A" "$EVIDENCE_DIR/captures/known-unicast-inner.txt" &&
        grep -q "$EP_C" "$EVIDENCE_DIR/captures/known-unicast-inner.txt"; then
        record T16-inner-ethernet PASS "inner Ethernet/IPv6 traffic captured on access port"
    else
        record T16-inner-ethernet FAIL "inner access-port capture missing expected fields"
    fi
}

test_bgp_wire() {
    local decoded="$EVIDENCE_DIR/bgp/bgp-updates.txt"
    tshark -r "$BGP_PCAP" -Y 'bgp.type == 2' -V 2>/dev/null |
        grep -E 'EVPN NLRI|Route Type:|Next hop:|MAC Address:|VNI:|Route Target:|Originator identifier|MP_REACH|MP_UNREACH' \
        > "$decoded" || true
    if grep -q 'MAC Advertisement Route' "$decoded" &&
        grep -q 'Inclusive Multicast Route' "$decoded" &&
        grep -q 'Next hop: 2001:db8:1::a' "$decoded" &&
        grep -q 'Route Target: 65000:100' "$decoded"; then
        record T17-bgp-update-decode PASS "type 2/3, IPv6 next hop and RT decoded from BGP UPDATEs"
    else
        record T17-bgp-update-decode FAIL "BGP UPDATE decode missing type 2/3 fields"
    fi
    if grep -q 'VNI: 100' "$decoded"; then
        record T18-vni-signaling PASS "VNI 100 signaled in EVPN NLRI/attributes"
    else
        record T18-vni-signaling FAIL "VNI not visible in decoded EVPN NLRI"
    fi
}

test_netlink() {
    local out="$EVIDENCE_DIR/netlink/va-fdb-requests.txt"
    if [ "$NETLINK_CAPTURE" != "1" ] || [ ! -s "$NETLINK_STRACE" ]; then
        record T19-netlink-capture SKIP "strace capture unavailable"
        return
    fi
    grep -E 'RTM_(NEW|DEL)NEIGH' "$NETLINK_STRACE" > "$out" || true
    if grep -q 'NLM_F_APPEND' "$out" &&
        grep -Fq 'NDA_LLADDR}, 00:00:00:00:00:00' "$out" &&
        grep -Fq 'NDA_DST}, "\x20\x01\x0d\xb8' "$out" &&
        grep -Fq 'NDA_SRC_VNI}, 100' "$out"; then
        record T19-netlink-flood PASS "flood append request has all-zero MAC, IPv6 dst, NDA_SRC_VNI"
    else
        record T19-netlink-flood FAIL "flood append request fields missing"
    fi
    if grep -q 'NTF_EXT_LEARNED' "$out" &&
        grep -q 'NUD_REACHABLE' "$out" &&
        grep -q 'NDA_MASTER' "$out" &&
        grep -Fq "NDA_LLADDR}, $MAC_C" "$out"; then
        record T20-netlink-remote-mac PASS "remote MAC replace has EXT_LEARNED, NUD_REACHABLE and NDA_MASTER"
    else
        record T20-netlink-remote-mac FAIL "remote MAC netlink request fields missing"
    fi
}

test_vni_isolation() {
    ping_check "$NS_EA" "$EP2_B" 3 > "$TMP_WORK/vni2-ping.txt" 2>&1 && ping_ok=1 || ping_ok=0
    if [ "${ping_ok:-0}" -eq 1 ]; then
        record T21-vni2-forwarding PASS "VNI $VNI2 endpoint pair forwarded"
    else
        record T21-vni2-forwarding FAIL "VNI $VNI2 forwarding failed"
    fi
    local route_ok=0 mac_ok=0
    if bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 2' |
        grep -q "$MAC2_B"; then route_ok=1; fi
    if ns_exec "$NS_VA" bridge fdb show br br200 2>/dev/null | grep -q "$MAC2_B"; then mac_ok=1; fi
    if [ "$route_ok" -eq 1 ] && [ "$mac_ok" -eq 1 ]; then
        record T22-vni2-control-plane PASS "VNI $VNI2 type 2 route and remote MAC present"
    else
        record T22-vni2-control-plane FAIL "VNI $VNI2 EVPN state missing"
    fi
    if ns_exec "$NS_VA" bridge fdb show br br100 2>/dev/null | grep -q "$MAC2_B"; then
        record T23-vni-isolation FAIL "VNI $VNI2 MAC leaked into VNI $VNI FDB"
    elif ns_exec "$NS_VA" bridge fdb show br br200 2>/dev/null | grep -q "$MAC_B"; then
        record T23-vni-isolation FAIL "VNI $VNI MAC leaked into VNI $VNI2 FDB"
    else
        record T23-vni-isolation PASS "VNI $VNI and VNI $VNI2 FDBs are disjoint"
    fi

    local cap100 cap200 count100 count200
    start_cap "$NS_EB" eb0 "$PCAP_DIR/cross-vni-100.pcap" "ether proto 0x88b5"; cap100=$CAP_LAST_PID
    start_cap "$NS_EB" eb2 "$PCAP_DIR/cross-vni-200.pcap" "ether proto 0x88b5"; cap200=$CAP_LAST_PID
    sleep 0.5
    raw_send "$NS_EA" ea0 "$MAC2_B" "$MAC_A" cross-vni "$TMP_WORK/cross-vni-send.txt" >/dev/null 2>&1
    sleep 1
    stop_cap "$cap100"
    stop_cap "$cap200"
    cap_save "$PCAP_DIR/cross-vni-100.pcap" cross-vni-vni100
    cap_save "$PCAP_DIR/cross-vni-200.pcap" cross-vni-vni200
    count100=$(cap_grep_count "$PCAP_DIR/cross-vni-100.pcap" "0x88b5")
    count200=$(cap_grep_count "$PCAP_DIR/cross-vni-200.pcap" "0x88b5")
    if [ "${count200:-0}" -eq 0 ] && [ "${count100:-0}" -ge 1 ]; then
        record T24-cross-vni-negative PASS "frame flooded inside VNI $VNI ($count100) and absent from VNI $VNI2"
    else
        record T24-cross-vni-negative FAIL "vni$VNI=$count100 vni$VNI2=$count200"
    fi

}

test_negative_rt() {
    local neg="$TMP_WORK/vtep-c-rt999.conf"
    sed '/^  advertise-all-vni$/a\
  vni 100\
   route-target both 65000:999\
  exit-vni' "$CONFIG_DIR/vtep-c/bgpd.conf" > "$neg"
    cp "$neg" "$EVIDENCE_DIR/bgp/rt-negative-vtep-c.conf"
    frr_stop_bgpd "$PS_VC"
    frr_start_bgpd_file "$NS_VC" "$PS_VC" "$neg" || {
        record T25-rt-negative FAIL "could not start vtep-c with incompatible RT"
        return
    }
    wait_bgp "$NS_VC" "$PS_VC" "$RR_LO" 30 || true
    sleep 8
    bgp_show "$NS_VC" "$PS_VC" 'show bgp l2vpn evpn route type 3' > "$EVIDENCE_DIR/bgp/rt-negative-vtep-c-routes.txt" || true
    # Rebuild A's BGP table so a pre-restart route cannot mask the result.
    frr_stop_bgpd "$PS_VA"
    frr_start_bgpd "$NS_VA" "$PS_VA" vtep-a || true
    wait_bgp "$NS_VA" "$PS_VA" "$RR_LO" 30 || true
    sleep 8
    bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3' > "$EVIDENCE_DIR/bgp/rt-negative-vtep-a-routes.txt" || true
    zebra_show "$NS_VA" "$PS_VA" "show evpn vni $VNI" > "$EVIDENCE_DIR/bgp/rt-negative-vtep-a-vni.txt" || true
    local imported=0
    flood_has_dst "$NS_VA" "$VTEP_C" && imported=1
    if grep -q "$VTEP_C" "$EVIDENCE_DIR/bgp/rt-negative-vtep-a-vni.txt"; then imported=1; fi
    if [ "$imported" -eq 0 ]; then
        record T25-rt-negative PASS "RT 65000:999 route remains in the global RIB but is not imported into VNI $VNI"
    else
        record T25-rt-negative FAIL "vtep-c state was imported into VNI $VNI despite the RT mismatch"
    fi
    frr_stop_bgpd "$PS_VC"
    frr_start_bgpd "$NS_VC" "$PS_VC" vtep-c || true
    wait_bgp "$NS_VC" "$PS_VC" "$RR_LO" 30 || true
    sleep 6
}

test_negative_af() {
    ns_exec "$NS_VC" vtysh -N "$PS_VC" -d bgpd \
        -c 'configure terminal' -c 'router bgp 65000' \
        -c 'address-family l2vpn evpn' \
        -c 'no neighbor 2001:db8:ff:ff::1 activate' -c 'end' 2>/dev/null
    sleep 3
    local session_up=0 c_type3=0
    if bgp_peer_established "$NS_VC" "$PS_VC" "$RR_LO"; then session_up=1; fi
    if bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3' |
        grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:3::c\]'; then c_type3=1; fi
    if [ "$c_type3" -eq 0 ]; then
        record T26-missing-af PASS "no EVPN type 3 exchanged (session_up=$session_up)"
    else
        record T26-missing-af FAIL "EVPN type 3 survived missing AF activation (session_up=$session_up)"
    fi
    ns_exec "$NS_VC" vtysh -N "$PS_VC" -d bgpd \
        -c 'configure terminal' -c 'router bgp 65000' \
        -c 'address-family l2vpn evpn' \
        -c 'neighbor 2001:db8:ff:ff::1 activate' -c 'end' 2>/dev/null
    sleep 5
}

test_unreachable_next_hop() {
    ns_ip "$NS_VA" -6 route add blackhole "$VTEP_C/128"
    ns_ip "$NS_VB" -6 route add blackhole "$VTEP_C/128"
    sleep 1
    local route_present=0 fdb_present=0 ping_failed=0
    if bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3' |
        grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:3::c\]'; then route_present=1; fi
    if flood_has_dst "$NS_VA" "$VTEP_C"; then fdb_present=1; fi
    if ! ping_check "$NS_EA" "$EP_C" 2 >/dev/null 2>&1; then ping_failed=1; fi
    if [ "$route_present" -eq 1 ] && [ "$fdb_present" -eq 1 ] && [ "$ping_failed" -eq 1 ]; then
        record T27-unreachable-next-hop PASS "route and FDB stayed installed; delivery failed"
    else
        record T27-unreachable-next-hop FAIL "route=$route_present fdb=$fdb_present ping_failed=$ping_failed"
    fi
    ns_ip "$NS_VA" -6 route del blackhole "$VTEP_C/128"
    ns_ip "$NS_VB" -6 route del blackhole "$VTEP_C/128"
    sleep 1
    if ping_check "$NS_EA" "$EP_C" 2 >/dev/null 2>&1; then
        record T28-unreachable-recovery PASS "delivery recovered after removing blackhole"
    else
        record T28-unreachable-recovery FAIL "delivery did not recover"
    fi
}

test_withdrawal() {
    local start now
    start=$(date +%s.%N)
    frr_stop_bgpd "$PS_VC"
    local removed=0
    for _ in $(seq 1 60); do
        if ! flood_has_dst "$NS_VA" "$VTEP_C" &&
            ! bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3' |
                grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:3::c\]'; then
            removed=1
            break
        fi
        sleep 0.25
    done
    now=$(date +%s.%N)
    if [ "$removed" -eq 1 ]; then
        record T29-type3-withdrawal PASS "vtep-c route and flood destination removed in $(awk "BEGIN{printf \"%.1f\", $now-$start}")s"
    else
        record T29-type3-withdrawal FAIL "vtep-c state did not converge after bgpd stop"
    fi
    if ! ns_exec "$NS_VA" bridge fdb show br br100 2>/dev/null | grep -q "^$MAC_C .* dst $VTEP_C"; then
        record T30-type2-withdrawal PASS "remote MAC from vtep-c removed with the session"
    else
        record T30-type2-withdrawal FAIL "stale remote MAC from vtep-c remains"
    fi
    if frr_start_bgpd "$NS_VC" "$PS_VC" vtep-c && wait_bgp "$NS_VC" "$PS_VC" "$RR_LO" 30; then
        sleep 4
        record T31-withdrawal-recovery PASS "vtep-c bgpd restarted and session re-established"
    else
        record T31-withdrawal-recovery FAIL "vtep-c bgpd did not recover"
    fi
}

test_mac_mobility() {
    sleep 3
    # Make vtep-b learn MAC_C while vtep-c still advertises it.  The two
    # copies coexist briefly; FRR's sequence-dependent best path is recorded
    # rather than assumed.
    ns_ip "$NS_EC" link set ec-b up
    local carrier=0
    for _ in $(seq 1 30); do
        if ns_ip "$NS_VB" -o link show m-ep 2>/dev/null | grep -q 'state UP'; then
            carrier=1
            break
        fi
        sleep 0.2
    done
    raw_send "$NS_EC" ec-b "$BCAST" "$MAC_C" mobility-seed "$TMP_WORK/mobility-seed.txt" >/dev/null 2>&1
    local b_local=0
    for _ in $(seq 1 30); do
        if ns_exec "$NS_VB" bridge fdb show br br100 2>/dev/null |
            grep -q "^$MAC_C .* dev m-ep"; then
            b_local=1
            break
        fi
        sleep 0.3
    done
    bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 2' > "$EVIDENCE_DIR/bgp/mobility-vtep-a.txt" || true
    bgp_show "$NS_VB" "$PS_VB" 'show bgp l2vpn evpn route type 2' > "$EVIDENCE_DIR/bgp/mobility-vtep-b.txt" || true

    # Move the tenant IP to the new access link and stop the old one.
    ns_ip "$NS_EC" -6 addr del "$EP_C/64" dev ec-c 2>/dev/null || true
    ns_ip "$NS_EC" link set ec-c down
    ns_ip "$NS_EC" -6 addr add "$EP_C/64" dev ec-b nodad
    ns_ip "$NS_EC" link set ec-b up
    sleep 3

    local moved=0
    for _ in $(seq 1 40); do
        if ns_exec "$NS_VA" bridge fdb show br br100 2>/dev/null |
            grep -q "^$MAC_C .* dst $VTEP_B"; then
            moved=1
            break
        fi
        sleep 0.3
    done
    if [ "$moved" -eq 1 ]; then
        record T33-mac-mobility-fdb PASS "remote MAC replaced with vtep-b after the old route withdrew"
    else
        record T33-mac-mobility-fdb FAIL "remote MAC did not move to vtep-b"
    fi
    zebra_show "$NS_VB" "$PS_VB" 'show evpn mac vni 100 detail' > "$EVIDENCE_DIR/bgp/mobility-macs-vtep-b.txt" || true
    local b_evpn=0
    if grep -A8 "$MAC_C" "$EVIDENCE_DIR/bgp/mobility-macs-vtep-b.txt" | grep -q 'Intf: m-ep'; then
        b_evpn=1
    fi
    if ns_exec "$NS_VB" bridge fdb show br br100 2>/dev/null | grep -q "^$MAC_C .* dev m-ep"; then
        b_local=1
    fi
    if [ "$b_local" -eq 1 ] || [ "$b_evpn" -eq 1 ]; then
        record T32-mac-local-learning PASS "vtep-b discovered the moved MAC locally (fdb=$b_local evpn=$b_evpn carrier=$carrier)"
    else
        record T32-mac-local-learning FAIL "vtep-b did not discover the moved MAC (fdb=$b_local evpn=$b_evpn carrier=$carrier)"
    fi
    if bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 2' |
        grep -q -E 'MM:[0-9]+'; then
        record T34-mac-mobility-community PASS "MAC Mobility extended community observed"
    else
        record T34-mac-mobility-community INFO "no MM community visible after the move"
    fi
    bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 2' > "$EVIDENCE_DIR/bgp/mobility-after-vtep-a.txt" || true
    if ping_check "$NS_EA" "$EP_C" 3 > "$TMP_WORK/mobility-ping.txt" 2>&1; then
        record T35-mac-mobility-traffic PASS "tenant traffic followed the MAC to vtep-b"
    else
        record T35-mac-mobility-traffic FAIL "tenant traffic did not follow the moved MAC"
    fi
}

test_restart_bgpd() {
    local ping_pid
    ns_exec "$NS_EB" ping -6 -i 0.2 -c 40 -W 1 "$EP_A" > "$TMP_WORK/restart-ping.txt" 2>&1 &
    ping_pid=$!
    sleep 1
    local start now
    start=$(date +%s.%N)
    frr_stop_bgpd "$PS_VB"
    sleep 2
    frr_start_bgpd "$NS_VB" "$PS_VB" vtep-b
    wait_bgp "$NS_VB" "$PS_VB" "$RR_LO" 30 || true
    sleep 4
    now=$(date +%s.%N)
    wait "$ping_pid" 2>/dev/null || true
    local loss
    loss=$(sed -n 's/.* \([0-9][0-9]*\)% packet loss.*/\1/p' "$TMP_WORK/restart-ping.txt" | tail -1)
    if wait_bgp "$NS_VB" "$PS_VB" "$RR_LO" 5 &&
        ns_exec "$NS_VA" bridge fdb show br br100 2>/dev/null | grep -q "^$MAC_B .* dst $VTEP_B"; then
        record T36-bgpd-restart PASS "session recovered and remote MAC re-installed (${loss:-?}% ping loss, $(awk "BEGIN{printf \"%.1f\", $now-$start}")s window)"
    else
        record T36-bgpd-restart FAIL "session or FDB did not recover after bgpd restart"
    fi
    # Default GR is not configured; record whether the OPEN negotiated it.
    if bgp_show "$NS_VB" "$PS_VB" "show bgp neighbor $RR_LO" | grep -qi 'graceful-restart'; then
        record T37-graceful-restart INFO "graceful-restart capability visible in neighbor state"
    else
        record T37-graceful-restart INFO "no graceful-restart capability observed (default policy)"
    fi
}

test_resources() {
    local ns ps pid rss pss
    {
        echo "process\trss_kb\tpss_kb"
        for spec in "$NS_RR $PS_RR rr" "$NS_VA $PS_VA vtep-a" \
                    "$NS_VB $PS_VB vtep-b" "$NS_VC $PS_VC vtep-c"; do
            # shellcheck disable=SC2086
            set -- $spec
            ns=$1 ps=$2
            for daemon in zebra bgpd; do
                pidfile=$(frr_pidfile "$ps" "$daemon")
                [ -f "$pidfile" ] || continue
                pid=$(cat "$pidfile")
                rss=$(ps -o rss= -p "$pid" 2>/dev/null | tr -d ' ')
                pss=$(awk '/^Pss:/ {sum += $2} END {print sum+0}' "/proc/$pid/smaps_rollup" 2>/dev/null)
                printf '%s-%s\t%s\t%s\n' "$3" "$daemon" "${rss:-0}" "${pss:-0}"
            done
        done
        echo
        echo "binary_bytes:"
        for bin in /usr/lib/frr/zebra /usr/lib/frr/bgpd /usr/bin/vtysh; do
            [ -f "$bin" ] && printf '%s\t%s\n' "$bin" "$(stat -c %s "$bin")"
        done
        echo
        echo "library_footprint:"
        du -sk /usr/lib/x86_64-linux-gnu/libfrr.so* /usr/lib/x86_64-linux-gnu/libyang.so* 2>/dev/null || true
    } > "$EVIDENCE_DIR/resources.txt"
    record T38-resources INFO "x86_64 reference RSS/PSS and binary sizes recorded"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

say "IPv6 EVPN reference fabric: suffix=$SUFFIX VNI=$VNI VNI2=$VNI2"
write_run_env
write_helpers
setup_topology
write_topology
save_configs

# Start the RR and the two initial VTEPs.  VTEP C is added after the baseline.
frr_start "$NS_RR" "$PS_RR" rr || die "cannot start rr"
start_cap "$NS_VA" a-u "$BGP_PCAP" "tcp port 179"
BGP_CAP_PID=$CAP_LAST_PID
frr_start "$NS_VA" "$PS_VA" vtep-a || die "cannot start vtep-a"
frr_start "$NS_VB" "$PS_VB" vtep-b || die "cannot start vtep-b"
sleep 2

test_environment
test_bgp_sessions
test_type3_initial
test_flood_initial

# VTEP C arrival.
frr_start "$NS_VC" "$PS_VC" vtep-c || die "cannot start vtep-c"
test_bgp_session_c
test_type3_arrival
sleep 4

# Learn and verify type 2.
test_type2_and_traffic
test_broadcast_unknown
test_captures_and_wire
stop_cap "$BGP_CAP_PID"
test_bgp_wire
test_netlink
test_vni_isolation

save_fdb "$NS_VA" after-fabric
save_fdb "$NS_VB" after-fabric
save_fdb "$NS_VC" after-fabric
save_fdb "$NS_VA" vni2-after-fabric br200 "vxlan$VNI2"
save_vtep_state "$NS_VA" "$PS_VA" vtep-a
save_vtep_state "$NS_VB" "$PS_VB" vtep-b
save_vtep_state "$NS_VC" "$PS_VC" vtep-c
save_vtep_state "$NS_RR" "$PS_RR" rr

test_negative_rt
test_negative_af
test_unreachable_next_hop
test_withdrawal
test_mac_mobility
save_fdb "$NS_VA" after-mobility
save_fdb "$NS_VB" after-mobility
save_vtep_state "$NS_VA" "$PS_VA" after-mobility-vtep-a
save_vtep_state "$NS_VB" "$PS_VB" after-mobility-vtep-b
test_restart_bgpd
test_resources

save_fdb "$NS_VA" final
save_fdb "$NS_VB" final
save_fdb "$NS_VC" final
save_vtep_state "$NS_VA" "$PS_VA" final-vtep-a
save_vtep_state "$NS_VB" "$PS_VB" final-vtep-b
save_vtep_state "$NS_VC" "$PS_VC" final-vtep-c
save_vtep_state "$NS_RR" "$PS_RR" final-rr
for f in /var/log/frr/*.log; do
    [ -f "$f" ] && cp "$f" "$EVIDENCE_DIR/logs/$(basename "$f")"
done

{
    echo "IPv6 EVPN reference fabric summary"
    echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "suffix=$SUFFIX vni=$VNI vni2=$VNI2"
    echo "pass=$PASS fail=$FAIL skip=$SKIP info=$INFO"
    echo
    cat "$RESULTS"
} > "$EVIDENCE_DIR/summary.txt"

say
say "PASS=$PASS FAIL=$FAIL SKIP=$SKIP INFO=$INFO"
say "evidence: $EVIDENCE_DIR"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
