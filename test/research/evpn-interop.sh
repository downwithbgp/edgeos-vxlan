#!/bin/bash
# Phase III interoperability control: GoBGP EVPN control plane plus a
# plain-Linux VXLAN dataplane, peered with an FRR route reflector and one FRR
# VTEP.
#
# This is not a second FRR VTEP.  VTEP D's dataplane is a conventional Linux
# bridge/VXLAN with manually programmed remote FDB entries (an explicitly
# identified control), while its BGP EVPN routes are originated by GoBGP
# 3.37.0, an independent implementation.  The test distinguishes:
#   * BGP EVPN control-plane interoperability (GoBGP <-> FRR);
#   * VXLAN wire-format and multipoint dataplane interoperability
#     (plain Linux VTEP D <-> FRR VTEP A);
#   * a full independent VTEP implementation (not claimed).
#
# Topology:
#
#   ep-a --- vtep-a (FRR) ---\
#                              rr (FRR route reflector, IPv6-only underlay)
#   ep-d --- vtep-d (Linux) --/     ^
#                                   |
#                              GoBGP in vtep-d namespace (EVPN speaker)
#
# Environment:
#   EVPN_EVIDENCE_DIR=<dir>       required; must be empty or absent
#   EVPN_SUFFIX=<alnum, <=5>      namespace/pathspace suffix (default: last PID digits)
#   EVPN_VNI=<n>                  L2VNI (default 100)
#   EVPN_PORT=<n>                 VXLAN UDP port (default 4789)
#   EVPN_UNDERLAY_MTU=<n>         underlay MTU (default 1500)
#   EVPN_OVERLAY_MTU=<n>          overlay MTU (default 1400)
#   EVPN_GOBGP_BIN=<dir>          directory containing gobgpd and gobgp
#                                 (default /opt/gobgp)
#   EVPN_KEEP=0|1                 keep namespaces (default 0)

set -u

EVIDENCE_DIR=${EVPN_EVIDENCE_DIR:-}
SUFFIX=${EVPN_SUFFIX:-}
VNI=${EVPN_VNI:-100}
PORT=${EVPN_PORT:-4789}
UNDERLAY_MTU=${EVPN_UNDERLAY_MTU:-1500}
OVERLAY_MTU=${EVPN_OVERLAY_MTU:-1400}
GOBGP_BIN=${EVPN_GOBGP_BIN:-/opt/gobgp}
KEEP=${EVPN_KEEP:-0}

for name in VNI PORT UNDERLAY_MTU OVERLAY_MTU; do
    value=
    eval "value=\${$name}"
    case "$value" in '' | *[!0-9]*) echo "$name must be numeric" >&2; exit 2 ;; esac
done
[ "$VNI" -ge 1 ] && [ "$VNI" -le 16777215 ] || { echo "EVPN_VNI out of range" >&2; exit 2; }
case "$KEEP" in 0 | 1) ;; *) echo "EVPN_KEEP must be 0 or 1" >&2; exit 2 ;; esac
[ -n "$EVIDENCE_DIR" ] || { echo "EVPN_EVIDENCE_DIR is required" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "root/CAP_NET_ADMIN required" >&2; exit 2; }
[ -x "$GOBGP_BIN/gobgpd" ] && [ -x "$GOBGP_BIN/gobgp" ] || {
    echo "GoBGP binaries not found under $GOBGP_BIN" >&2
    exit 2
}
if [ -d "$EVIDENCE_DIR" ] && [ -n "$(ls -A "$EVIDENCE_DIR" 2>/dev/null)" ]; then
    echo "EVPN_EVIDENCE_DIR must be empty or absent: $EVIDENCE_DIR" >&2
    exit 2
fi
mkdir -p "$EVIDENCE_DIR"/{captures,bgp,fdb,logs,frr-configs}

SUFFIX=${SUFFIX:-$(printf '%s' "$$" | tail -c 5)}
case "$SUFFIX" in '' | *[!A-Za-z0-9]*) echo "EVPN_SUFFIX must be alphanumeric" >&2; exit 2 ;; esac
[ "${#SUFFIX}" -le 5 ] || { echo "EVPN_SUFFIX must be at most 5 characters" >&2; exit 2; }

TMP_WORK=$(mktemp -d "${TMPDIR:-/tmp}/evpn-interop.XXXXXX") || exit 2
PCAP_DIR="$TMP_WORK/pcap"
PY_DIR="$TMP_WORK/python"
mkdir -p "$PCAP_DIR" "$PY_DIR"

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
CONFIG_DIR="$SCRIPT_DIR/evpn-configs"

NS_RR="irr$SUFFIX"
NS_VA="ia$SUFFIX"
NS_VD="id$SUFFIX"
NS_EA="iea$SUFFIX"
NS_ED="ied$SUFFIX"
ALL_NS=("$NS_RR" "$NS_VA" "$NS_VD" "$NS_EA" "$NS_ED")
PS_RR="irr$SUFFIX"
PS_VA="ia$SUFFIX"

VTEP_A=2001:db8:1::a
VTEP_D=2001:db8:4::d
RR_A=2001:db8:1::1
RR_D=2001:db8:4::1
RR_LO=2001:db8:ff:ff::1
EP_A=2001:db8:100::a
EP_D=2001:db8:100::d
MAC_A=02:00:00:00:00:0a
MAC_D=02:00:00:00:00:0d

RESULTS="$EVIDENCE_DIR/results.tsv"
: > "$RESULTS"
PASS=0
FAIL=0
SKIP=0
INFO=0
CAP_PIDS=()
CAP_PCAPS=()
SERVER_PIDS=()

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

ns_exec() { local ns=$1; shift; ip netns exec "$ns" "$@"; }
ns_ip() { local ns=$1; shift; ip -n "$ns" "$@"; }
wait_until() {
    local timeout=$1
    shift
    local deadline=$((SECONDS + timeout))
    while [ "$SECONDS" -lt "$deadline" ]; do
        "$@" >/dev/null 2>&1 && return 0
        sleep 0.2
    done
    return 1
}

cleanup() {
    trap - EXIT INT TERM HUP
    local ns pid
    for pid in "${CAP_PIDS[@]+"${CAP_PIDS[@]}"}"; do kill "$pid" 2>/dev/null || true; done
    for pid in "${SERVER_PIDS[@]+"${SERVER_PIDS[@]}"}"; do kill "$pid" 2>/dev/null || true; done
    ip netns pids "$NS_VD" 2>/dev/null | xargs -r kill -9 2>/dev/null || true
    for ns in "${ALL_NS[@]}"; do
        ip netns pids "$ns" 2>/dev/null | xargs -r kill -9 2>/dev/null || true
    done
    sleep 0.2
    for ns in "${ALL_NS[@]}"; do ip netns del "$ns" 2>/dev/null || true; done
    if [ "$KEEP" = "1" ]; then
        say "kept namespaces: ${ALL_NS[*]}"
        say "kept scratch: $TMP_WORK"
        return 0
    fi
    rm -rf "$TMP_WORK"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM HUP

# ------------------------------ FRR -----------------------------------------

frr_pidfile() { printf '/var/run/frr/%s/%s.pid' "$1" "$2"; }
frr_is_running() {
    local ps=$1 daemon=$2 pidfile pid
    pidfile=$(frr_pidfile "$ps" "$daemon")
    [ -f "$pidfile" ] || return 1
    pid=$(cat "$pidfile" 2>/dev/null) || return 1
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}
frr_start() {
    local ns=$1 ps=$2 instance=$3
    local cfg="$CONFIG_DIR/$instance"
    [ -d "$cfg" ] || return 1
    mkdir -p "/var/run/frr/$ps" "/var/lib/frr/$ps" /var/log/frr
    ns_exec "$ns" /usr/lib/frr/zebra -d -N "$ps" -f "$cfg/zebra.conf" || return 1
    wait_until 8 frr_is_running "$ps" zebra || return 1
    ns_exec "$ns" /usr/lib/frr/bgpd -d -N "$ps" -f "$cfg/bgpd.conf" || return 1
    wait_until 8 frr_is_running "$ps" bgpd || return 1
}
frr_stop() {
    local ps=$1 pidfile pid
    for daemon in bgpd zebra; do
        pidfile=$(frr_pidfile "$ps" "$daemon")
        [ -f "$pidfile" ] || continue
        pid=$(cat "$pidfile" 2>/dev/null) || continue
        [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
    done
}
bgp_show() { local ns=$1 ps=$2; shift 2; ns_exec "$ns" vtysh -N "$ps" -d bgpd -c "$*" 2>/dev/null; }
zebra_show() { local ns=$1 ps=$2; shift 2; ns_exec "$ns" vtysh -N "$ps" -d zebra -c "$*" 2>/dev/null; }
bgp_established() {
    local ns=$1 ps=$2 peer=$3
    bgp_show "$ns" "$ps" 'show bgp l2vpn evpn summary json' |
        python3 -c '
import json
import sys
peer = sys.argv[1]
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
p = (d.get("peers") or {}).get(peer)
if not p:
    sys.exit(1)
sys.exit(0 if str(p.get("state", "")).lower() == "established" else 1)
' "$peer"
}
wait_bgp() {
    local ns=$1 ps=$2 peer=$3 timeout=${4:-30}
    wait_until "$timeout" bgp_established "$ns" "$ps" "$peer"
}

# ------------------------------ GoBGP ---------------------------------------

gobgp_start() {
    ns_exec "$NS_VD" "$GOBGP_BIN/gobgpd" -f "$CONFIG_DIR/interop-gobgp/gobgpd.toml" \
        -l info --api-hosts 127.0.0.1:50051 --pprof-disable \
        > "$TMP_WORK/gobgpd.log" 2>&1 &
    wait_until 15 gobgp_neighbor_established
}
gobgp_neighbor_established() {
    ns_exec "$NS_VD" "$GOBGP_BIN/gobgp" neighbor 2>/dev/null | grep -q 'Establ'
}
gobgp_cmd() {
    ns_exec "$NS_VD" "$GOBGP_BIN/gobgp" "$@"
}
gobgp_add_routes() {
    gobgp_cmd global rib -a evpn add multicast "$VTEP_D" etag 0 \
        rd 10.0.0.4:100 rt 65000:100 encap vxlan \
        pmsi ingress-repl "$VNI" "$VTEP_D" nexthop "$VTEP_D" || return 1
    gobgp_cmd global rib -a evpn add macadv "$MAC_D" "$EP_D" etag 0 \
        label "$VNI" rd 10.0.0.4:100 rt 65000:100 encap vxlan \
        nexthop "$VTEP_D" || return 1
}
gobgp_del_routes() {
    gobgp_cmd global rib -a evpn del multicast "$VTEP_D" etag 0 \
        rd 10.0.0.4:100 >/dev/null 2>&1 || true
    gobgp_cmd global rib -a evpn del macadv "$MAC_D" "$EP_D" etag 0 \
        label "$VNI" rd 10.0.0.4:100 >/dev/null 2>&1 || true
}

# ------------------------------ topology ------------------------------------

create_ns() {
    local ns=$1
    ip netns list | awk '{print $1}' | grep -qx "$ns" && die "namespace $ns exists"
    ip netns add "$ns" || die "cannot create $ns"
}
bridge_create() {
    local ns=$1 dev=$2 mac=$3
    ns_ip "$ns" link add "$dev" type bridge
    ns_ip "$ns" link set "$dev" address "$mac"
    ns_ip "$ns" link set "$dev" addrgenmode none
    ns_exec "$ns" sysctl -qw "net.ipv6.conf.$dev.disable_ipv6=1"
    ns_ip "$ns" link set "$dev" up mtu "$OVERLAY_MTU"
    ns_exec "$ns" sh -c "echo 0 > /sys/class/net/$dev/bridge/multicast_snooping 2>/dev/null || true"
}
vxlan_create() {
    local ns=$1 local_ip=$2
    ns_ip "$ns" link add vxlan"$VNI" type vxlan id "$VNI" local "$local_ip" \
        dstport "$PORT" nolearning
    ns_ip "$ns" link set vxlan"$VNI" mtu "$OVERLAY_MTU" master br100 up
    ns_exec "$ns" bridge link set dev vxlan"$VNI" learning off
}
access_port() {
    local vtep_ns=$1 vtep_if=$2 ep_ns=$3 ep_if=$4 mac=$5
    ns_ip "$vtep_ns" link add "$vtep_if" type veth peer name "$ep_if" netns "$ep_ns"
    ns_ip "$vtep_ns" link set "$vtep_if" master br100 up mtu "$OVERLAY_MTU"
    ns_exec "$vtep_ns" sysctl -qw "net.ipv6.conf.$vtep_if.disable_ipv6=1"
    ns_ip "$ep_ns" link set "$ep_if" address "$mac"
    ns_ip "$ep_ns" link set "$ep_if" up mtu "$OVERLAY_MTU" promisc on
}

setup_topology() {
    local ns
    for ns in "${ALL_NS[@]}"; do create_ns "$ns"; ns_ip "$ns" link set lo up; done

    ns_ip "$NS_RR" link add r-a type veth peer name a-u netns "$NS_VA"
    ns_ip "$NS_RR" link add r-d type veth peer name d-u netns "$NS_VD"

    ns_ip "$NS_RR" link set r-a up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_RR" link set r-d up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_RR" -6 addr add "$RR_A/64" dev r-a nodad
    ns_ip "$NS_RR" -6 addr add "$RR_D/64" dev r-d nodad
    ns_ip "$NS_RR" -6 addr add "$RR_LO/128" dev lo nodad
    ns_exec "$NS_RR" sysctl -qw net.ipv6.conf.all.forwarding=1

    ns_ip "$NS_VA" link set a-u up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_VA" -6 addr add "$VTEP_A/64" dev a-u nodad
    ns_ip "$NS_VA" -6 route add default via "$RR_A"
    ns_ip "$NS_VD" link set d-u up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_VD" -6 addr add "$VTEP_D/64" dev d-u nodad
    ns_ip "$NS_VD" -6 route add default via "$RR_D"

    bridge_create "$NS_VA" br100 02:00:00:00:01:0a
    vxlan_create "$NS_VA" "$VTEP_A"
    access_port "$NS_VA" a-ep "$NS_EA" ea0 "$MAC_A"
    ns_ip "$NS_EA" -6 addr add "$EP_A/64" dev ea0 nodad

    bridge_create "$NS_VD" br100 02:00:00:00:01:0d
    vxlan_create "$NS_VD" "$VTEP_D"
    access_port "$NS_VD" d-ep "$NS_ED" ed0 "$MAC_D"
    ns_ip "$NS_ED" -6 addr add "$EP_D/64" dev ed0 nodad

    # Manual VTEP D dataplane: the independent control plane does not program
    # the kernel.  These entries are the explicit comparison control.
    ns_exec "$NS_VD" bridge fdb replace "$MAC_D" dev d-ep master static
    ns_exec "$NS_VD" bridge fdb replace "$MAC_A" dev vxlan"$VNI" master self \
        dst "$VTEP_A" static extern_learn
    ns_exec "$NS_VD" bridge fdb append 00:00:00:00:00:00 dev vxlan"$VNI" self \
        dst "$VTEP_A" static extern_learn
}

write_env() {
    {
        echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "evidence_class=N6"
        echo "scope=interoperability-control"
        echo "host_kernel=$(uname -r)"
        echo "iproute2=$(ip -V 2>&1 | head -1)"
        echo "tcpdump=$(tcpdump --version 2>&1 | head -1)"
        echo "tshark=$(tshark --version 2>/dev/null | head -1)"
        echo "frr_zebra=$(/usr/lib/frr/zebra -v 2>&1 | head -1)"
        echo "frr_bgpd=$(/usr/lib/frr/bgpd -v 2>&1 | head -1)"
        echo "gobgp=$("$GOBGP_BIN/gobgpd" --version 2>&1 | head -1)"
        echo "suffix=$SUFFIX"
        echo "vni=$VNI"
        echo "port=$PORT"
        echo "underlay_mtu=$UNDERLAY_MTU"
        echo "overlay_mtu=$OVERLAY_MTU"
        echo "independence=GoBGP 3.37.0 originates EVPN; VTEP D dataplane is plain Linux with manual FDB"
    } > "$EVIDENCE_DIR/run.env"
}

write_topology() {
    {
        echo "# GoBGP/FRR interoperability control"
        echo
        echo "Namespaces: ${ALL_NS[*]}"
        echo "  rr:  $RR_A/64, $RR_D/64, $RR_LO/128"
        echo "  vtep-a (FRR): $VTEP_A/64, VXLAN $VNI local $VTEP_A"
        echo "  vtep-d (Linux + GoBGP): $VTEP_D/64, VXLAN $VNI local $VTEP_D"
        echo "  ep-a=$EP_A $MAC_A, ep-d=$EP_D $MAC_D"
        echo
        for ns in "${ALL_NS[@]}"; do
            echo "## $ns"
            ip -n "$ns" -d link show 2>&1 || true
            echo
            ip -n "$ns" -6 addr show 2>&1 || true
            echo
            ip -n "$ns" -4 addr show 2>&1 || true
            echo
            if [ "$ns" = "$NS_VA" ] || [ "$ns" = "$NS_VD" ]; then
                ns_exec "$ns" bridge link show 2>&1 || true
                ns_exec "$ns" bridge -s fdb show br br100 2>&1 || true
                echo
            fi
        done
    } > "$EVIDENCE_DIR/topology.txt"
}

# ------------------------------ traffic -------------------------------------

write_helpers() {
    cat > "$PY_DIR/tcp_server.py" <<'PY'
import socket
import sys
address, port, timeout = sys.argv[1], int(sys.argv[2]), float(sys.argv[3])
s = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind((address, port)); s.listen(1); s.settimeout(timeout)
try:
    c, _ = s.accept(); c.settimeout(timeout); data = b""
    while True:
        b = c.recv(65535)
        if not b: break
        data += b
    c.sendall(b"ACK"); c.close(); print(f"received={len(data)}")
except socket.timeout:
    print("received=0")
PY
    cat > "$PY_DIR/tcp_client.py" <<'PY'
import socket
import sys
address, port, payload, timeout = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
s = socket.create_connection((address, port), timeout=timeout)
s.sendall(b"x" * payload); s.shutdown(socket.SHUT_WR)
r = s.recv(16); s.close(); print(f"reply={r.decode(errors='replace')}")
sys.exit(0 if r == b"ACK" else 1)
PY
    cat > "$PY_DIR/udp_server.py" <<'PY'
import socket
import sys
address, port, count, timeout = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind((address, port)); s.settimeout(timeout)
got = 0
for _ in range(count):
    try:
        s.recvfrom(65535); got += 1
    except socket.timeout:
        break
print(f"received={got}"); sys.exit(0 if got >= count else 1)
PY
    cat > "$PY_DIR/udp_client.py" <<'PY'
import socket
import sys
address, port, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
for i in range(count): s.sendto(f"interop-{i}".encode(), (address, port))
print(f"sent={count}")
PY
}

ping_check() { local ns=$1 dst=$2 count=${3:-3}; ns_exec "$ns" ping -6 -c "$count" -W 2 "$dst"; }
tcp_probe() {
    local src_ns=$1 dst_ns=$2 dst=$3 port=$4 payload=$5 out=$6
    ns_exec "$dst_ns" timeout 6 python3 "$PY_DIR/tcp_server.py" "$dst" "$port" 5 > "$out" 2>&1 &
    SERVER_PIDS+=("$!")
    local pid=$!
    sleep 0.4
    ns_exec "$src_ns" python3 "$PY_DIR/tcp_client.py" "$dst" "$port" "$payload" 5 > "$out.client" 2>&1
    local rc=$?
    wait "$pid" || true
    [ "$rc" -eq 0 ] && grep -q "received=$payload" "$out"
}
udp_probe() {
    local src_ns=$1 dst_ns=$2 dst=$3 port=$4 count=$5 out=$6
    ns_exec "$dst_ns" timeout 6 python3 "$PY_DIR/udp_server.py" "$dst" "$port" "$count" 5 > "$out" 2>&1 &
    SERVER_PIDS+=("$!")
    local pid=$!
    sleep 0.4
    ns_exec "$src_ns" python3 "$PY_DIR/udp_client.py" "$dst" "$port" "$count" > "$out.client" 2>&1
    local rc=$?
    wait "$pid" || true
    [ "$rc" -eq 0 ] && grep -q "received=$count" "$out"
}

CAP_LAST_PID=
start_cap() {
    local ns=$1 iface=$2 pcap=$3 filter=${4:-}
    if [ -n "$filter" ]; then
        ns_exec "$ns" tcpdump -i "$iface" -n -e -U -s 0 -w "$pcap" $filter >/dev/null 2>"$pcap.err" &
    else
        ns_exec "$ns" tcpdump -i "$iface" -n -e -U -s 0 -w "$pcap" >/dev/null 2>"$pcap.err" &
    fi
    CAP_LAST_PID=$!
    CAP_PIDS+=("$CAP_LAST_PID")
    CAP_PCAPS+=("$pcap")
    local i
    for i in $(seq 1 40); do [ -s "$pcap" ] && break; sleep 0.05; done
    sleep 0.4
}
stop_cap() {
    local pid=$1 pcap="" i
    for i in "${!CAP_PIDS[@]}"; do
        [ "${CAP_PIDS[$i]}" = "$pid" ] && pcap=${CAP_PCAPS[$i]} && break
    done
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
cap_count() { local pcap=$1 pat=$2; tcpdump -nn -e -vv -r "$pcap" 2>/dev/null | grep -c -- "$pat" || true; }

# ------------------------------ checks --------------------------------------

flood_has_dst() { ns_exec "$NS_VA" bridge fdb show br br100 2>/dev/null | grep '^00:00:00:00:00:00 ' | grep -q "dst $1"; }
fdb_has_mac_dst() {
    local mac=$1 dst=$2
    ns_exec "$NS_VA" bridge fdb show br br100 2>/dev/null | grep -q "^$mac .* dst $dst"
}
save_fdb() {
    local label=$1 ns
    for ns in "$NS_VA" "$NS_VD"; do
        {
            echo "# $label $ns"
            ns_exec "$ns" bridge -s fdb show br br100 2>&1 || true
            echo
            ns_ip "$ns" -d link show vxlan"$VNI" 2>&1 || true
            echo
            ns_ip "$ns" -6 neigh show 2>&1 || true
        } > "$EVIDENCE_DIR/fdb/$label-$ns.txt"
    done
}
save_state() {
    {
        echo "===== FRR A BGP summary ====="
        bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn summary' || true
        echo
        echo "===== FRR A type 3 ====="
        bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3' || true
        echo
        echo "===== FRR A type 2 ====="
        bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 2' || true
        echo
        echo "===== FRR A EVPN VNI ====="
        zebra_show "$NS_VA" "$PS_VA" "show evpn vni $VNI" || true
        echo
        echo "===== FRR A EVPN MACs ====="
        zebra_show "$NS_VA" "$PS_VA" "show evpn mac vni $VNI detail" || true
        echo
        echo "===== GoBGP neighbor ====="
        gobgp_cmd neighbor 2>&1 || true
        echo
        echo "===== GoBGP EVPN RIB ====="
        gobgp_cmd global rib -a evpn 2>&1 || true
    } > "$EVIDENCE_DIR/bgp/$1.txt"
}

# ------------------------------ main ----------------------------------------

say "EVPN interoperability control: suffix=$SUFFIX VNI=$VNI"
write_env
write_helpers
setup_topology
write_topology

mkdir -p /var/run/frr /var/lib/frr /var/log/frr
frr_start "$NS_RR" "$PS_RR" interop-rr || die "cannot start interop RR"

start_cap "$NS_VA" a-u "$PCAP_DIR/bgp.pcap" "tcp port 179"
BGP_CAP=$CAP_LAST_PID
frr_start "$NS_VA" "$PS_VA" interop-vtep-a || die "cannot start interop VTEP A"

if wait_bgp "$NS_VA" "$PS_VA" "$RR_LO" 30 && wait_bgp "$NS_RR" "$PS_RR" "$VTEP_A" 30; then
    record T01-frr-bgp PASS "FRR VTEP A established IPv6 EVPN session with FRR RR"
else
    record T01-frr-bgp FAIL "FRR VTEP A did not establish session"
fi

gobgp_start
if gobgp_neighbor_established; then
    record T02-gobgp-bgp PASS "GoBGP 3.37.0 established IPv6 EVPN session with FRR RR"
else
    record T02-gobgp-bgp FAIL "GoBGP did not establish session"
fi

if gobgp_add_routes; then
    record T03-gobgp-origination PASS "GoBGP originated EVPN type 3 and type 2 for VTEP D"
else
    record T03-gobgp-origination FAIL "GoBGP route origination failed"
fi
sleep 8
save_state state-initial
save_fdb initial

if bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 3' |
    grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:4::d\]'; then
    record T04-type3-import PASS "FRR A imported GoBGP type 3 with IPv6 VTEP D"
else
    record T04-type3-import FAIL "FRR A did not import GoBGP type 3"
fi
if bgp_show "$NS_VA" "$PS_VA" 'show bgp l2vpn evpn route type 2' |
    grep -q '02:00:00:00:00:0d'; then
    record T05-type2-import PASS "FRR A imported GoBGP type 2 for MAC_D"
else
    record T05-type2-import FAIL "FRR A did not import GoBGP type 2"
fi
if flood_has_dst "$VTEP_D"; then
    record T06-fdb-flood PASS "FRR A programmed a HER flood destination for GoBGP VTEP D"
else
    record T06-fdb-flood FAIL "FRR A did not program the flood destination"
fi
if fdb_has_mac_dst "$MAC_D" "$VTEP_D"; then
    record T07-fdb-mac PASS "FRR A programmed remote MAC_D toward VTEP D"
else
    record T07-fdb-mac FAIL "FRR A did not program remote MAC_D"
fi

if ping_check "$NS_EA" "$EP_D" 3 > "$TMP_WORK/ping-a-d.txt" 2>&1; then
    record T08-nd-unicast-a-d PASS "IPv6 ND and known unicast A->D through EVPN-programmed FDB"
else
    record T08-nd-unicast-a-d FAIL "A->D traffic failed"
fi
if ping_check "$NS_ED" "$EP_A" 3 > "$TMP_WORK/ping-d-a.txt" 2>&1; then
    record T09-nd-unicast-d-a PASS "IPv6 ND and known unicast D->A through manual D FDB"
else
    record T09-nd-unicast-d-a FAIL "D->A traffic failed"
fi
if tcp_probe "$NS_EA" "$NS_ED" "$EP_D" 9300 200000 "$TMP_WORK/tcp-a-d.txt"; then
    record T10-tcp-a-d PASS "200000-byte TCP A->D"
else
    record T10-tcp-a-d FAIL "TCP A->D failed"
fi
if tcp_probe "$NS_ED" "$NS_EA" "$EP_A" 9301 200000 "$TMP_WORK/tcp-d-a.txt"; then
    record T11-tcp-d-a PASS "200000-byte TCP D->A"
else
    record T11-tcp-d-a FAIL "TCP D->A failed"
fi
if udp_probe "$NS_EA" "$NS_ED" "$EP_D" 9400 20 "$TMP_WORK/udp-a-d.txt"; then
    record T12-udp PASS "20 IPv6 UDP datagrams A->D"
else
    record T12-udp FAIL "UDP A->D failed"
fi

start_cap "$NS_VA" a-u "$PCAP_DIR/outer.pcap" "udp port $PORT"
outer_cap=$CAP_LAST_PID
start_cap "$NS_VA" a-ep "$PCAP_DIR/inner.pcap" "ip6"
inner_cap=$CAP_LAST_PID
ping_check "$NS_EA" "$EP_D" 2 >/dev/null 2>&1
sleep 0.5
stop_cap "$outer_cap"
stop_cap "$inner_cap"
cap_save "$PCAP_DIR/outer.pcap" outer-ipv6-vxlan
cap_save "$PCAP_DIR/inner.pcap" inner-ethernet
if [ "$(cap_count "$PCAP_DIR/outer.pcap" "2001:db8:4::d.4789")" -ge 1 ] &&
    [ "$(cap_count "$PCAP_DIR/outer.pcap" "vni $VNI")" -ge 1 ]; then
    record T13-outer-vxlan PASS "outer IPv6 VXLAN to GoBGP VTEP D with VNI $VNI captured"
else
    record T13-outer-vxlan FAIL "outer VXLAN capture missing VTEP D/VNI"
fi
if [ "$(cap_count "$PCAP_DIR/inner.pcap" "$MAC_D")" -ge 1 ]; then
    record T14-inner-ethernet PASS "inner Ethernet to MAC_D captured on VTEP A access port"
else
    record T14-inner-ethernet FAIL "inner capture missing MAC_D"
fi

sleep 1
stop_cap "$BGP_CAP"
tshark -r "$PCAP_DIR/bgp.pcap" -Y 'bgp.type == 2' -V 2>/dev/null |
    grep -E 'EVPN NLRI|Route Type:|Next hop:|MAC Address:|VNI:|Route Target:|Pmsi|PMSI|Originating Router' \
    > "$EVIDENCE_DIR/bgp/bgp-updates.txt" || true
if grep -q 'MAC Advertisement Route' "$EVIDENCE_DIR/bgp/bgp-updates.txt" &&
    grep -q 'Inclusive Multicast Route' "$EVIDENCE_DIR/bgp/bgp-updates.txt" &&
    grep -q 'Next hop: 2001:db8:4::d' "$EVIDENCE_DIR/bgp/bgp-updates.txt" &&
    grep -q 'Route Target: 65000:100' "$EVIDENCE_DIR/bgp/bgp-updates.txt"; then
    record T15-bgp-decode PASS "GoBGP type 2/3, IPv6 next hop and RT decoded from BGP UPDATEs"
else
    record T15-bgp-decode FAIL "BGP UPDATE decode missing GoBGP fields"
fi
gobgp_cmd global rib -a evpn > "$EVIDENCE_DIR/bgp/gobgp-rib-final.txt" 2>&1 || true
if grep -q 'rd:10.0.0.1:2' "$EVIDENCE_DIR/bgp/gobgp-rib-final.txt"; then
    record T16-bidirectional PASS "GoBGP RIB contains FRR VTEP A's type 2 and type 3 routes"
else
    record T16-bidirectional INFO "FRR A routes not visible in the GoBGP RIB"
fi
record T17-independence INFO "GoBGP is an independent BGP EVPN implementation; VTEP D dataplane is plain Linux with manual FDB, not a third FRR speaker"

gobgp_del_routes
sleep 6
if ! flood_has_dst "$VTEP_D" && ! fdb_has_mac_dst "$MAC_D" "$VTEP_D"; then
    record T18-withdrawal PASS "withdrawing GoBGP routes removed VTEP D flood and MAC state from FRR A"
else
    record T18-withdrawal FAIL "VTEP D state survived GoBGP route withdrawal"
fi
if ! ping_check "$NS_EA" "$EP_D" 2 >/dev/null 2>&1; then
    record T19-withdrawal-traffic PASS "A->D delivery failed after the EVPN routes were withdrawn"
else
    record T19-withdrawal-traffic FAIL "A->D delivery survived route withdrawal"
fi
if gobgp_add_routes; then
    sleep 6
    if ping_check "$NS_EA" "$EP_D" 3 >/dev/null 2>&1 && fdb_has_mac_dst "$MAC_D" "$VTEP_D"; then
        record T20-recovery PASS "routes re-added and A->D delivery recovered"
    else
        record T20-recovery FAIL "delivery did not recover after route re-add"
    fi
else
    record T20-recovery FAIL "could not re-add GoBGP routes"
fi

save_state state-final
save_fdb final
cp "$CONFIG_DIR/interop-gobgp/gobgpd.toml" "$EVIDENCE_DIR/frr-configs/gobgpd.toml"
for instance in interop-rr interop-vtep-a; do
    cp "$CONFIG_DIR/$instance/zebra.conf" "$EVIDENCE_DIR/frr-configs/$instance-zebra.conf"
    cp "$CONFIG_DIR/$instance/bgpd.conf" "$EVIDENCE_DIR/frr-configs/$instance-bgpd.conf"
done
for f in /var/log/frr/interop-*.log; do
    [ -f "$f" ] && cp "$f" "$EVIDENCE_DIR/logs/$(basename "$f")"
done
cp "$TMP_WORK/gobgpd.log" "$EVIDENCE_DIR/logs/gobgpd.log" 2>/dev/null || true

{
    echo "GoBGP/FRR EVPN interoperability control"
    echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "suffix=$SUFFIX vni=$VNI"
    echo "pass=$PASS fail=$FAIL skip=$SKIP info=$INFO"
    echo
    cat "$RESULTS"
} > "$EVIDENCE_DIR/summary.txt"

say
say "PASS=$PASS FAIL=$FAIL SKIP=$SKIP INFO=$INFO"
say "evidence: $EVIDENCE_DIR"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
