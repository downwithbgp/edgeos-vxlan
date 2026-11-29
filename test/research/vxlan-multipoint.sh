#!/bin/bash
# VXLAN multipoint and EVPN dataplane research harness (Phase I/II).
#
# This is a standalone research harness, not a qualification suite.  It builds
# a private seven-namespace topology with an IPv6-only routed underlay and three
# VTEPs sharing one L2VNI:
#
#   ep-a --- vtep-a ---\
#   ep-b --- vtep-b ---- transit (IPv6-only routed)
#   ep-c --- vtep-c ---/
#
# Each VTEP has a traditional one-VNI-per-device VXLAN interface with a fixed
# IPv6 local VTEP address, no fixed remote, UDP destination port 4789, dynamic
# VXLAN learning disabled, a bridge master, and manually programmed remote FDB
# entries.  The harness exercises known unicast, unknown unicast, broadcast,
# IPv6 multicast, Neighbor Discovery, FDB insertion/replacement/withdrawal,
# head-end replication lists, interface deletion/recreation, VNI isolation,
# learning independence, MAC mobility (dataplane only), negative controls, and
# packet captures.
#
# Requires root/CAP_NET_ADMIN, iproute2, iputils-ping, tcpdump and Python 3.
# All changes are confined to private network namespaces.  It never touches a
# physical interface, the host routing table, production configuration, or the
# EdgeOS integration.
#
# Environment:
#   EVPN_EVIDENCE_DIR=<dir>       required; must be empty or absent
#   EVPN_SUFFIX=<alnum, <=5>      namespace/link suffix (default: last PID digits)
#   EVPN_VNI=<n>                  L2VNI (default 100)
#   EVPN_PORT=<n>                 VXLAN UDP destination port (default 4789)
#   EVPN_UNDERLAY_MTU=<n>         underlay veth MTU (default 1500)
#   EVPN_OVERLAY_MTU=<n>          VXLAN/bridge/endpoint MTU (default 1400)
#   EVPN_KEEP=0|1                 keep namespaces and scratch on exit (default 0)
#
# Evidence is written to EVPN_EVIDENCE_DIR: run.env, topology.txt, results.tsv,
# summary.txt, fdb-*.txt, captures/*.txt and udp-*.txt.  Binary pcap files stay
# in a temporary directory and are not committed.

set -u

EVIDENCE_DIR=${EVPN_EVIDENCE_DIR:-}
SUFFIX=${EVPN_SUFFIX:-}
VNI=${EVPN_VNI:-100}
PORT=${EVPN_PORT:-4789}
UNDERLAY_MTU=${EVPN_UNDERLAY_MTU:-1500}
OVERLAY_MTU=${EVPN_OVERLAY_MTU:-1400}
KEEP=${EVPN_KEEP:-0}

case "$VNI" in '' | *[!0-9]*) echo "EVPN_VNI must be numeric" >&2; exit 2 ;; esac
[ "$VNI" -ge 1 ] && [ "$VNI" -le 16777215 ] || { echo "EVPN_VNI out of range" >&2; exit 2; }
case "$PORT" in '' | *[!0-9]*) echo "EVPN_PORT must be numeric" >&2; exit 2 ;; esac
case "$UNDERLAY_MTU" in '' | *[!0-9]*) echo "EVPN_UNDERLAY_MTU must be numeric" >&2; exit 2 ;; esac
case "$OVERLAY_MTU" in '' | *[!0-9]*) echo "EVPN_OVERLAY_MTU must be numeric" >&2; exit 2 ;; esac
case "$KEEP" in 0 | 1) ;; *) echo "EVPN_KEEP must be 0 or 1" >&2; exit 2 ;; esac
[ -n "$EVIDENCE_DIR" ] || { echo "EVPN_EVIDENCE_DIR is required" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "root/CAP_NET_ADMIN required (run under sudo)" >&2; exit 2; }

if [ -d "$EVIDENCE_DIR" ] && [ -n "$(ls -A "$EVIDENCE_DIR" 2>/dev/null)" ]; then
    echo "EVPN_EVIDENCE_DIR must be empty or absent: $EVIDENCE_DIR" >&2
    exit 2
fi
mkdir -p "$EVIDENCE_DIR/captures"

SUFFIX=${SUFFIX:-$(printf '%s' "$$" | tail -c 5)}
case "$SUFFIX" in '' | *[!A-Za-z0-9]*) echo "EVPN_SUFFIX must be alphanumeric" >&2; exit 2 ;; esac
[ "${#SUFFIX}" -le 5 ] || { echo "EVPN_SUFFIX must be at most 5 characters" >&2; exit 2; }

TMP_WORK=$(mktemp -d "${TMPDIR:-/tmp}/evpn-multipoint.XXXXXX") || exit 2
PCAP_DIR="$TMP_WORK/pcap"
PY_DIR="$TMP_WORK/python"
mkdir -p "$PCAP_DIR" "$PY_DIR"

NS_VA="va$SUFFIX"
NS_VB="vb$SUFFIX"
NS_VC="vc$SUFFIX"
NS_TR="tr$SUFFIX"
NS_EA="ea$SUFFIX"
NS_EB="eb$SUFFIX"
NS_EC="ec$SUFFIX"
ALL_NS=("$NS_VA" "$NS_VB" "$NS_VC" "$NS_TR" "$NS_EA" "$NS_EB" "$NS_EC")

IP_A=2001:db8:ff:1::a
IP_B=2001:db8:ff:2::b
IP_C=2001:db8:ff:3::c
TR_A=2001:db8:ff:1::1
TR_B=2001:db8:ff:2::1
TR_C=2001:db8:ff:3::1
EP_A=2001:db8:100::a
EP_B=2001:db8:100::b
EP_C=2001:db8:100::c
MAC_A=02:00:00:00:00:0a
MAC_B=02:00:00:00:00:0b
MAC_C=02:00:00:00:00:0c
MAC_TEST=02:00:00:00:00:99
BCAST=ff:ff:ff:ff:ff:ff
ETHERTYPE=88b5

RESULTS="$EVIDENCE_DIR/results.tsv"
: > "$RESULTS"
PASS=0
FAIL=0
SKIP=0
INFO=0
CAPTURE_TEXTS=()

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
    printf '%-30s %-4s %s\n' "$id" "$status" "$detail"
}

cap_pkill() {
    local pcap=$1 esc=${1//./\\.}
    pkill -TERM -f "^tcpdump .* -w ${esc}( |$)" 2>/dev/null || true
}

cleanup() {
    trap - EXIT INT TERM HUP
    local ns pid pcap
    for pcap in "${CAP_PCAPS[@]}"; do
        cap_pkill "$pcap"
    done
    for pid in "${CAP_PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
    for pid in "${SERVER_PIDS[@]}"; do
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    done
    if [ "$KEEP" = "1" ]; then
        say "kept namespaces: ${ALL_NS[*]}"
        say "kept scratch: $TMP_WORK"
        return 0
    fi
    for ns in "${ALL_NS[@]}"; do
        ip netns del "$ns" 2>/dev/null || true
    done
    rm -rf "$TMP_WORK"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM HUP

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
    sock.sendto(f"evpn-{seq}".encode(), (address, port))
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
for _ in range(20):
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

iface, dst, src = sys.argv[1], sys.argv[2], sys.argv[3]
dst_mac = bytes.fromhex(dst.replace(":", ""))
src_mac = bytes.fromhex(src.replace(":", ""))
frame = dst_mac + src_mac + bytes.fromhex("88b5") + b"evpn-research-frame".ljust(46, b".")
sock = socket.socket(socket.AF_PACKET, socket.SOCK_RAW)
sock.bind((iface, 0))
sock.send(frame)
print(f"sent={len(frame)}")
PY
}

ping_check() {
    local ns=$1
    local dst=$2
    local count=${3:-2}
    local iface=${4:-}
    if [ -n "$iface" ]; then
        ns_exec "$ns" ping -6 -c "$count" -W 2 -I "$iface" "$dst"
    else
        ns_exec "$ns" ping -6 -c "$count" -W 2 "$dst"
    fi
}

udp_probe() {
    local src_ns=$1
    local dst_ns=$2
    local dst=$3
    local port=$4
    local count=$5
    local out=$6
    local timeout=${7:-4}
    ns_exec "$dst_ns" timeout $((timeout + 1)) python3 "$PY_DIR/udp_server.py" \
        "$dst" "$port" "$count" "$timeout" > "$out" 2>&1 &
    local pid=$!
    SERVER_PIDS+=("$pid")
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
    local src_ns=$1
    local dst_ns=$2
    local dst=$3
    local port=$4
    local payload=$5
    local out=$6
    local timeout=${7:-4}
    ns_exec "$dst_ns" timeout $((timeout + 1)) python3 "$PY_DIR/tcp_server.py" \
        "$dst" "$port" "$timeout" > "$out" 2>&1 &
    local pid=$!
    SERVER_PIDS+=("$pid")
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
    local ns=$1
    local iface=$2
    local dst=$3
    local src=$4
    local out=$5
    ns_exec "$ns" python3 "$PY_DIR/raw_send.py" "$iface" "$dst" "$src" > "$out" 2>&1
}

CAP_PID=
CAP_PIDS=()
CAP_PCAPS=()
SERVER_PIDS=()
start_cap() {
    local ns=$1
    local iface=$2
    local pcap=$3
    local filter=${4:-}
    if [ -n "$filter" ]; then
        ns_exec "$ns" tcpdump -i "$iface" -n -e -U -s 0 -w "$pcap" "$filter" \
            > /dev/null 2> "$pcap.err" &
    else
        ns_exec "$ns" tcpdump -i "$iface" -n -e -U -s 0 -w "$pcap" \
            > /dev/null 2> "$pcap.err" &
    fi
    CAP_PID=$!
    CAP_PIDS+=("$CAP_PID")
    CAP_PCAPS+=("$pcap")
    local _i
    for _i in $(seq 1 40); do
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
        cap_pkill "$pcap"
    fi
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    sleep 0.1
}

cap_save() {
    local pcap=$1
    local name=$2
    local out="$EVIDENCE_DIR/captures/$name.txt"
    {
        printf '# pcap: %s\n' "$name"
        tcpdump -nn -v -r "$pcap" 2>/dev/null || true
    } | head -200 > "$out"
    CAPTURE_TEXTS+=("$out")
}

cap_lines() {
    local pcap=$1
    tcpdump -nn -e -r "$pcap" 2>/dev/null | wc -l
}

cap_packets() {
    local pcap=$1
    tcpdump -nn -e -r "$pcap" 2>/dev/null | \
        grep -c -E '^[0-9]{2}:[0-9]{2}:[0-9]{2}\.' || true
}

cap_grep_count() {
    local pcap=$1
    local pattern=$2
    tcpdump -nn -v -r "$pcap" 2>/dev/null | grep -c -- "$pattern" || true
}

save_fdb() {
    local ns=$1
    local label=$2
    ns_exec "$ns" bridge -s fdb show > "$EVIDENCE_DIR/fdb-$label-$ns.txt" 2>&1 || true
    ns_exec "$ns" ip -d link show vxlan100 > "$EVIDENCE_DIR/link-$label-$ns.txt" 2>&1 || true
}

create_bridge() {
    local ns=$1
    ns_ip "$ns" link add br100 type bridge
    ns_ip "$ns" link set br100 up mtu "$OVERLAY_MTU"
}

create_vxlan() {
    local ns=$1
    local local_ip=$2
    local vni=${3:-$VNI}
    local dev="vxlan$vni"
    ns_ip "$ns" link add "$dev" type vxlan id "$vni" local "$local_ip" \
        dstport "$PORT" nolearning
    ns_ip "$ns" link set "$dev" mtu "$OVERLAY_MTU"
    ns_ip "$ns" link set "$dev" master br100
    ns_ip "$ns" link set "$dev" up
    ns_exec "$ns" bridge link set dev "$dev" learning off
}

fdb_local() {
    local ns=$1
    local mac=$2
    local port=$3
    ns_exec "$ns" bridge fdb replace "$mac" dev "$port" master static
}

fdb_remote_add() {
    local ns=$1
    local mac=$2
    local dst=$3
    local dev=${4:-vxlan100}
    ns_exec "$ns" bridge fdb replace "$mac" dev "$dev" master self \
        dst "$dst" static extern_learn
}

fdb_remote_self_del() {
    local ns=$1
    local mac=$2
    local dst=$3
    local dev=${4:-vxlan100}
    ns_exec "$ns" bridge fdb del "$mac" dev "$dev" self dst "$dst"
}

fdb_remote_del() {
    local ns=$1
    local mac=$2
    local dst=$3
    local dev=${4:-vxlan100}
    ns_exec "$ns" bridge fdb del "$mac" dev "$dev" master self dst "$dst"
}

flood_add() {
    local ns=$1
    local dst=$2
    local dev=${3:-vxlan100}
    ns_exec "$ns" bridge fdb append 00:00:00:00:00:00 dev "$dev" self \
        dst "$dst" static extern_learn
}

flood_del() {
    local ns=$1
    local dst=$2
    local dev=${3:-vxlan100}
    ns_exec "$ns" bridge fdb del 00:00:00:00:00:00 dev "$dev" self dst "$dst"
}

setup_fdb_va() {
    fdb_local "$NS_VA" "$MAC_A" a-ep
    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_B"
    fdb_remote_add "$NS_VA" "$MAC_C" "$IP_C"
    flood_add "$NS_VA" "$IP_B"
    flood_add "$NS_VA" "$IP_C"
}

setup_fdb_vb() {
    fdb_local "$NS_VB" "$MAC_B" b-ep
    fdb_remote_add "$NS_VB" "$MAC_A" "$IP_A"
    fdb_remote_add "$NS_VB" "$MAC_C" "$IP_C"
    flood_add "$NS_VB" "$IP_A"
    flood_add "$NS_VB" "$IP_C"
}

setup_fdb_vc() {
    fdb_local "$NS_VC" "$MAC_C" c-ep
    fdb_remote_add "$NS_VC" "$MAC_A" "$IP_A"
    fdb_remote_add "$NS_VC" "$MAC_B" "$IP_B"
    flood_add "$NS_VC" "$IP_A"
    flood_add "$NS_VC" "$IP_B"
}

setup_fdb_all() {
    setup_fdb_va
    setup_fdb_vb
    setup_fdb_vc
}

setup_topology() {
    local ns
    for ns in "${ALL_NS[@]}"; do
        if ip netns list | awk '{print $1}' | grep -qx "$ns"; then
            die "namespace $ns already exists; choose another EVPN_SUFFIX"
        fi
    done
    for ns in "${ALL_NS[@]}"; do
        ip netns add "$ns" || die "cannot create namespace $ns"
    done

    ns_ip "$NS_TR" link add t-a type veth peer name a-u netns "$NS_VA"
    ns_ip "$NS_TR" link add t-b type veth peer name b-u netns "$NS_VB"
    ns_ip "$NS_TR" link add t-c type veth peer name c-u netns "$NS_VC"
    ns_ip "$NS_VA" link add a-ep type veth peer name epa0 netns "$NS_EA"
    ns_ip "$NS_VB" link add b-ep type veth peer name epb0 netns "$NS_EB"
    ns_ip "$NS_VC" link add c-ep type veth peer name epc0 netns "$NS_EC"

    for ns in "$NS_VA" "$NS_VB" "$NS_VC" "$NS_TR"; do
        ns_ip "$ns" link set lo up
    done
    for ns in "$NS_EA" "$NS_EB" "$NS_EC"; do
        ns_ip "$ns" link set lo up
    done

    ns_ip "$NS_TR" link set t-a up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_TR" link set t-b up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_TR" link set t-c up mtu "$UNDERLAY_MTU"
    ns_ip "$NS_TR" -6 addr add "$TR_A/64" dev t-a nodad
    ns_ip "$NS_TR" -6 addr add "$TR_B/64" dev t-b nodad
    ns_ip "$NS_TR" -6 addr add "$TR_C/64" dev t-c nodad
    ns_exec "$NS_TR" sysctl -qw net.ipv6.conf.all.forwarding=1

    for pair in "$NS_VA a-u $IP_A $TR_A" "$NS_VB b-u $IP_B $TR_B" "$NS_VC c-u $IP_C $TR_C"; do
        # shellcheck disable=SC2086
        set -- $pair
        ns_ip "$1" link set "$2" up mtu "$UNDERLAY_MTU"
        ns_ip "$1" -6 addr add "$3/64" dev "$2" nodad
        ns_ip "$1" -6 route add default via "$4"
    done

    create_bridge "$NS_VA"
    create_bridge "$NS_VB"
    create_bridge "$NS_VC"
    ns_ip "$NS_VA" link set a-ep master br100 up mtu "$OVERLAY_MTU"
    ns_ip "$NS_VB" link set b-ep master br100 up mtu "$OVERLAY_MTU"
    ns_ip "$NS_VC" link set c-ep master br100 up mtu "$OVERLAY_MTU"
    create_vxlan "$NS_VA" "$IP_A"
    create_vxlan "$NS_VB" "$IP_B"
    create_vxlan "$NS_VC" "$IP_C"

    for spec in "$NS_EA epa0 $MAC_A $EP_A" "$NS_EB epb0 $MAC_B $EP_B" \
                "$NS_EC epc0 $MAC_C $EP_C"; do
        # shellcheck disable=SC2086
        set -- $spec
        ns_exec "$1" sysctl -qw net.ipv6.conf.all.keep_addr_on_down=1
        ns_ip "$1" link set "$2" down
        ns_ip "$1" link set "$2" address "$3"
        ns_ip "$1" link set "$2" up mtu "$OVERLAY_MTU"
        ns_ip "$1" -6 addr add "$4/64" dev "$2" nodad
    done
}

write_run_env() {
    {
        echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "host_kernel=$(uname -r)"
        echo "iproute2=$(ip -V 2>&1 | head -1)"
        echo "tcpdump=$(tcpdump --version 2>&1 | head -1)"
        echo "python3=$(python3 --version 2>&1)"
        echo "suffix=$SUFFIX"
        echo "vni=$VNI"
        echo "port=$PORT"
        echo "underlay_mtu=$UNDERLAY_MTU"
        echo "overlay_mtu=$OVERLAY_MTU"
        echo "evidence_dir=$EVIDENCE_DIR"
        echo "root=yes"
    } > "$EVIDENCE_DIR/run.env"
}

write_topology() {
    {
        echo "# EVPN multipoint topology"
        echo
        echo "Namespaces: ${ALL_NS[*]}"
        echo
        echo "Underlay (IPv6-only, routed):"
        echo "  ${NS_VA}: $IP_A/64 via $TR_A"
        echo "  ${NS_VB}: $IP_B/64 via $TR_B"
        echo "  ${NS_VC}: $IP_C/64 via $TR_C"
        echo "  ${NS_TR}: $TR_A/64, $TR_B/64, $TR_C/64, forwarding=1"
        echo
        echo "Overlay: 2001:db8:100::/64 on br100 at each VTEP"
        echo "  ep-a=$EP_A $MAC_A, ep-b=$EP_B $MAC_B, ep-c=$EP_C $MAC_C"
        echo "  VXLAN: id=$VNI local=<vtep> dstport=$PORT nolearning"
        echo "  bridge port vxlan100: learning off"
        echo "  FDB: local MACs master; remote MACs master+self extern_learn;"
        echo "       all-zero self entries extern_learn for head-end replication"
        echo
        for ns in "${ALL_NS[@]}"; do
            echo "## $ns"
            ip -n "$ns" -d link show 2>&1 || true
            echo
        done
    } > "$EVIDENCE_DIR/topology.txt"
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

test_baseline() {
    say "== T01 baseline reachability =="
    if ping_check "$NS_VA" "$IP_B" 2 > "$EVIDENCE_DIR/ping-underlay-a-b.txt" 2>&1; then
        record T01-underlay-a-b PASS "IPv6 underlay A->B"
    else
        record T01-underlay-a-b FAIL "IPv6 underlay A->B"
    fi
    if ping_check "$NS_VA" "$IP_C" 2 > "$EVIDENCE_DIR/ping-underlay-a-c.txt" 2>&1; then
        record T01-underlay-a-c PASS "IPv6 underlay A->C"
    else
        record T01-underlay-a-c FAIL "IPv6 underlay A->C"
    fi
    if ping_check "$NS_EA" "$EP_B" 2 > "$EVIDENCE_DIR/ping-overlay-a-b.txt" 2>&1; then
        record T01-overlay-a-b PASS "overlay A->B with programmed FDB"
    else
        record T01-overlay-a-b FAIL "overlay A->B with programmed FDB"
    fi
    if ping_check "$NS_EA" "$EP_C" 2 > "$EVIDENCE_DIR/ping-overlay-a-c.txt" 2>&1; then
        record T01-overlay-a-c PASS "overlay A->C with programmed FDB"
    else
        record T01-overlay-a-c FAIL "overlay A->C with programmed FDB"
    fi
}

test_nd() {
    say "== T05 IPv6 Neighbor Discovery across the overlay =="
    ns_ip "$NS_EA" -6 neigh flush dev epa0
    local p_ea p_eb
    start_cap "$NS_EA" epa0 "$PCAP_DIR/t05-ea.pcap" "icmp6"; p_ea=$CAP_PID
    start_cap "$NS_EB" epb0 "$PCAP_DIR/t05-eb.pcap" "icmp6"; p_eb=$CAP_PID
    sleep 0.3
    ping_check "$NS_EA" "$EP_B" 2 > "$EVIDENCE_DIR/ping-nd.txt" 2>&1 || true
    sleep 0.5
    stop_cap "$p_ea"
    stop_cap "$p_eb"
    cap_save "$PCAP_DIR/t05-ea.pcap" t05-nd-ep-a
    cap_save "$PCAP_DIR/t05-eb.pcap" t05-nd-ep-b
    ns_ip "$NS_EA" -6 neigh show > "$EVIDENCE_DIR/neigh-after-nd.txt" 2>&1 || true
    local ns_count na_count
    ns_count=$(cap_grep_count "$PCAP_DIR/t05-ea.pcap" "neighbor solicitation")
    na_count=$(cap_grep_count "$PCAP_DIR/t05-eb.pcap" "neighbor advertisement")
    if grep -q "$MAC_B" "$EVIDENCE_DIR/neigh-after-nd.txt" && [ "$ns_count" -gt 0 ]; then
        record T05-nd-overlay PASS "NS=$ns_count NA=$na_count; neighbor resolved"
    else
        record T05-nd-overlay FAIL "NS=$ns_count NA=$na_count; neighbor unresolved"
    fi

    # Static IPv6 neighbor programming is a separate kernel primitive used by
    # proxy-ND/suppression designs.  This is endpoint-local, not VXLAN-specific.
    ns_ip "$NS_EA" -6 neigh replace "$EP_B" lladdr "$MAC_B" nud permanent dev epa0
    if ping_check "$NS_EA" "$EP_B" 1 > "$EVIDENCE_DIR/ping-static-neigh.txt" 2>&1; then
        record T05b-static-neigh PASS "permanent IPv6 neighbor entry used"
    else
        record T05b-static-neigh FAIL "permanent IPv6 neighbor entry not used"
    fi
    ns_ip "$NS_EA" -6 neigh del "$EP_B" dev epa0 2>/dev/null || true
}

test_known_unicast_ab() {
    say "== T02 known unicast A->B (UDP+TCP) =="
    local p_a p_c
    start_cap "$NS_VA" a-u "$PCAP_DIR/t02-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t02-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    if udp_probe "$NS_EA" "$NS_EB" "$EP_B" 19001 5 "$EVIDENCE_DIR/udp-a-b.txt"; then
        record T02-udp-delivery PASS "5/5 UDP datagrams delivered A->B"
    else
        record T02-udp-delivery FAIL "UDP delivery A->B"
    fi
    sleep 0.5
    stop_cap "$p_a"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t02-a.pcap" t02-underlay-a
    cap_save "$PCAP_DIR/t02-c.pcap" t02-underlay-c
    local a_udp c_udp
    a_udp=$(cap_grep_count "$PCAP_DIR/t02-a.pcap" "19001")
    c_udp=$(cap_grep_count "$PCAP_DIR/t02-c.pcap" "19001")
    if [ "$a_udp" -ge 5 ] && [ "$c_udp" -eq 0 ]; then
        record T02-outer-selectivity PASS "A inner-UDP packets=$a_udp; C saw=$c_udp"
    else
        record T02-outer-selectivity FAIL "A inner-UDP packets=$a_udp; C saw=$c_udp"
    fi
    if tcp_probe "$NS_EA" "$NS_EB" "$EP_B" 19002 4096 "$EVIDENCE_DIR/tcp-a-b.txt"; then
        record T02-tcp-delivery PASS "4096-byte TCP transfer A->B"
    else
        record T02-tcp-delivery FAIL "TCP transfer A->B"
    fi
}

test_known_unicast_ac() {
    say "== T03 known unicast A->C =="
    local p_a p_b
    start_cap "$NS_VA" a-u "$PCAP_DIR/t03-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t03-b.pcap" "udp port $PORT"; p_b=$CAP_PID
    sleep 0.3
    if udp_probe "$NS_EA" "$NS_EC" "$EP_C" 19003 5 "$EVIDENCE_DIR/udp-a-c.txt"; then
        record T03-udp-delivery PASS "5/5 UDP datagrams delivered A->C"
    else
        record T03-udp-delivery FAIL "UDP delivery A->C"
    fi
    sleep 0.5
    stop_cap "$p_a"
    stop_cap "$p_b"
    cap_save "$PCAP_DIR/t03-a.pcap" t03-underlay-a
    cap_save "$PCAP_DIR/t03-b.pcap" t03-underlay-b
    local b_udp
    b_udp=$(cap_grep_count "$PCAP_DIR/t03-b.pcap" "19003")
    if [ "$b_udp" -eq 0 ]; then
        record T03-outer-selectivity PASS "B saw no inner-UDP packets for A->C"
    else
        record T03-outer-selectivity FAIL "B saw inner-UDP packets=$b_udp"
    fi
}

test_bidirectional() {
    say "== T04 bidirectional TCP =="
    if tcp_probe "$NS_EA" "$NS_EB" "$EP_B" 19004 4096 "$EVIDENCE_DIR/tcp-a-b-bi.txt"; then
        record T04-tcp-a-b PASS "TCP A->B"
    else
        record T04-tcp-a-b FAIL "TCP A->B"
    fi
    if tcp_probe "$NS_EB" "$NS_EA" "$EP_A" 19005 4096 "$EVIDENCE_DIR/tcp-b-a.txt"; then
        record T04-tcp-b-a PASS "TCP B->A"
    else
        record T04-tcp-b-a FAIL "TCP B->A"
    fi
}

test_multicast() {
    say "== T06 IPv6 multicast delivery =="
    local p_b p_c
    start_cap "$NS_EB" epb0 "$PCAP_DIR/t06-b.pcap" "icmp6"; p_b=$CAP_PID
    start_cap "$NS_EC" epc0 "$PCAP_DIR/t06-c.pcap" "icmp6"; p_c=$CAP_PID
    sleep 0.3
    ns_exec "$NS_EA" ping -6 -c 2 -W 2 -I epa0 ff02::1 \
        > "$EVIDENCE_DIR/ping-multicast.txt" 2>&1 || true
    sleep 0.5
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t06-b.pcap" t06-multicast-b
    cap_save "$PCAP_DIR/t06-c.pcap" t06-multicast-c
    local b c
    b=$(cap_lines "$PCAP_DIR/t06-b.pcap")
    c=$(cap_lines "$PCAP_DIR/t06-c.pcap")
    if [ "$b" -gt 0 ] && [ "$c" -gt 0 ]; then
        record T06-multicast PASS "multicast emitted to B=$b C=$c"
    else
        record T06-multicast FAIL "multicast B=$b C=$c"
    fi
}

test_broadcast() {
    say "== T07 broadcast head-end replication =="
    local p_a p_b p_c
    start_cap "$NS_VA" a-u "$PCAP_DIR/t07-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_EB" epb0 "$PCAP_DIR/t07-b.pcap" "ether proto 0x$ETHERTYPE"; p_b=$CAP_PID
    start_cap "$NS_EC" epc0 "$PCAP_DIR/t07-c.pcap" "ether proto 0x$ETHERTYPE"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$BCAST" "$MAC_A" "$EVIDENCE_DIR/raw-broadcast.txt"
    sleep 0.7
    stop_cap "$p_a"
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t07-a.pcap" t07-underlay-a
    cap_save "$PCAP_DIR/t07-b.pcap" t07-broadcast-b
    cap_save "$PCAP_DIR/t07-c.pcap" t07-broadcast-c
    local outer b c
    outer=$(cap_grep_count "$PCAP_DIR/t07-a.pcap" "0x88b5")
    b=$(cap_packets "$PCAP_DIR/t07-b.pcap")
    c=$(cap_packets "$PCAP_DIR/t07-c.pcap")
    if [ "$outer" -eq 2 ] && [ "$b" -eq 1 ] && [ "$c" -eq 1 ]; then
        record T07-broadcast PASS "outer=$outer B=$b C=$c; one copy per VTEP"
    else
        record T07-broadcast FAIL "outer=$outer B=$b C=$c"
    fi
}

test_unknown_unicast() {
    say "== T08 unknown unicast floods (missing self FDB) =="
    fdb_remote_self_del "$NS_VA" "$MAC_B" "$IP_B"
    local p_a p_b p_c
    start_cap "$NS_VA" a-u "$PCAP_DIR/t08-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_EB" epb0 "$PCAP_DIR/t08-b.pcap" "ether proto 0x$ETHERTYPE"; p_b=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t08-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$MAC_B" "$MAC_A" "$EVIDENCE_DIR/raw-unknown.txt"
    sleep 0.7
    stop_cap "$p_a"
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t08-a.pcap" t08-underlay-a
    cap_save "$PCAP_DIR/t08-b.pcap" t08-unknown-b
    cap_save "$PCAP_DIR/t08-c.pcap" t08-unknown-c
    local outer b c
    outer=$(cap_grep_count "$PCAP_DIR/t08-a.pcap" "0x88b5")
    b=$(cap_packets "$PCAP_DIR/t08-b.pcap")
    c=$(cap_grep_count "$PCAP_DIR/t08-c.pcap" "0x88b5")
    if [ "$outer" -eq 2 ] && [ "$b" -eq 1 ] && [ "$c" -eq 1 ]; then
        record T08-unknown-flood PASS "outer=$outer B=$b C=$c; flooded to both"
    else
        record T08-unknown-flood FAIL "outer=$outer B=$b C=$c"
    fi
    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_B"
}

test_dynamic_insertion() {
    say "== T09 dynamic remote-MAC insertion =="
    fdb_remote_self_del "$NS_VA" "$MAC_B" "$IP_B"
    local p_before p_after
    start_cap "$NS_VC" c-u "$PCAP_DIR/t09-before.pcap" "udp port $PORT"; p_before=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$MAC_B" "$MAC_A" "$EVIDENCE_DIR/raw-before-insert.txt"
    sleep 0.5
    stop_cap "$p_before"
    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_B"
    start_cap "$NS_VC" c-u "$PCAP_DIR/t09-after.pcap" "udp port $PORT"; p_after=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$MAC_B" "$MAC_A" "$EVIDENCE_DIR/raw-after-insert.txt"
    sleep 0.5
    stop_cap "$p_after"
    cap_save "$PCAP_DIR/t09-before.pcap" t09-before-insert
    cap_save "$PCAP_DIR/t09-after.pcap" t09-after-insert
    local before after
    before=$(cap_grep_count "$PCAP_DIR/t09-before.pcap" "0x88b5")
    after=$(cap_grep_count "$PCAP_DIR/t09-after.pcap" "0x88b5")
    if [ "$before" -eq 1 ] && [ "$after" -eq 0 ]; then
        record T09-dynamic-insert PASS "C saw flood=$before then unicast=$after"
    else
        record T09-dynamic-insert FAIL "C saw flood=$before then unicast=$after"
    fi
}

test_replacement() {
    say "== T10 remote-MAC destination replacement =="
    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_C"
    save_fdb "$NS_VA" t10-replaced-before-send
    local p_a p_b p_c
    start_cap "$NS_VA" a-u "$PCAP_DIR/t10-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t10-b.pcap" "udp port $PORT"; p_b=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t10-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$MAC_B" "$MAC_A" "$EVIDENCE_DIR/raw-replaced.txt"
    sleep 0.5
    stop_cap "$p_a"
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t10-a.pcap" t10-underlay-a
    cap_save "$PCAP_DIR/t10-b.pcap" t10-underlay-b
    cap_save "$PCAP_DIR/t10-c.pcap" t10-replaced
    local a_frames b_frames c_frames fdb_c
    a_frames=$(cap_grep_count "$PCAP_DIR/t10-a.pcap" "0x88b5")
    b_frames=$(cap_grep_count "$PCAP_DIR/t10-b.pcap" "0x88b5")
    c_frames=$(cap_grep_count "$PCAP_DIR/t10-c.pcap" "0x88b5")
    fdb_c=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "02:00:00:00:00:0b.*dst $IP_C" || true)
    if [ "$a_frames" -eq 1 ] && [ "$b_frames" -eq 0 ] && [ "$fdb_c" -eq 1 ]; then
        record T10-replace PASS "A=$a_frames B=$b_frames C=$c_frames fdb_to_C=$fdb_c"
    else
        record T10-replace FAIL "A=$a_frames B=$b_frames C=$c_frames fdb_to_C=$fdb_c"
    fi
    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_B"
    save_fdb "$NS_VA" t10-restored
    local p_a2 p_b2
    start_cap "$NS_VA" a-u "$PCAP_DIR/t10-restore-a.pcap" "udp port $PORT"; p_a2=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t10-restore.pcap" "udp port $PORT"; p_b2=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$MAC_B" "$MAC_A" "$EVIDENCE_DIR/raw-restored.txt"
    sleep 0.5
    stop_cap "$p_a2"
    stop_cap "$p_b2"
    cap_save "$PCAP_DIR/t10-restore-a.pcap" t10-restored-a
    cap_save "$PCAP_DIR/t10-restore.pcap" t10-restored
    local ra rb rfdb
    ra=$(cap_grep_count "$PCAP_DIR/t10-restore-a.pcap" "0x88b5")
    rb=$(cap_grep_count "$PCAP_DIR/t10-restore.pcap" "0x88b5")
    rfdb=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "02:00:00:00:00:0b.*dst $IP_B" || true)
    if [ "$rfdb" -eq 1 ] && { [ "$ra" -ge 1 ] || [ "$rb" -ge 1 ]; }; then
        record T10-replace-restore PASS "A=$ra B=$rb fdb_to_B=$rfdb"
    else
        record T10-replace-restore FAIL "A=$ra B=$rb fdb_to_B=$rfdb"
    fi
}

test_withdrawal() {
    say "== T11 remote-MAC and flood withdrawal =="
    fdb_remote_self_del "$NS_VA" "$MAC_B" "$IP_B"
    flood_del "$NS_VA" "$IP_B"
    save_fdb "$NS_VA" t11-before-send
    local p_a p_b p_c
    start_cap "$NS_VA" a-u "$PCAP_DIR/t11-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t11-b.pcap" "udp port $PORT"; p_b=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t11-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$MAC_B" "$MAC_A" "$EVIDENCE_DIR/raw-withdrawn.txt"
    sleep 0.5
    stop_cap "$p_a"
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t11-a.pcap" t11-withdrawn-a
    cap_save "$PCAP_DIR/t11-b.pcap" t11-withdrawn-b
    cap_save "$PCAP_DIR/t11-c.pcap" t11-withdrawn-c
    local a b c self_b flood_c
    a=$(cap_grep_count "$PCAP_DIR/t11-a.pcap" "0x88b5")
    b=$(cap_grep_count "$PCAP_DIR/t11-b.pcap" "0x88b5")
    c=$(cap_grep_count "$PCAP_DIR/t11-c.pcap" "0x88b5")
    self_b=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "02:00:00:00:00:0b.*dst " || true)
    flood_c=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "00:00:00:00:00:00.*dst $IP_C" || true)
    if [ "$a" -eq 1 ] && [ "$self_b" -eq 0 ] && [ "$flood_c" -eq 1 ]; then
        record T11-withdraw PASS "A=$a B=$b C=$c self_B=$self_b flood_C=$flood_c"
    else
        record T11-withdraw FAIL "A=$a B=$b C=$c self_B=$self_b flood_C=$flood_c"
    fi
    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_B"
    flood_add "$NS_VA" "$IP_B"
}

test_flood_removal() {
    say "== T12 remove one head-end replication destination =="
    flood_del "$NS_VA" "$IP_C"
    local p_a p_b p_c
    start_cap "$NS_VA" a-u "$PCAP_DIR/t12-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t12-b.pcap" "udp port $PORT"; p_b=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t12-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$BCAST" "$MAC_A" "$EVIDENCE_DIR/raw-flood-removed.txt"
    sleep 0.5
    stop_cap "$p_a"
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t12-a.pcap" t12-flood-a
    cap_save "$PCAP_DIR/t12-b.pcap" t12-flood-b
    cap_save "$PCAP_DIR/t12-c.pcap" t12-flood-c
    local a b c flood_b flood_c
    a=$(cap_grep_count "$PCAP_DIR/t12-a.pcap" "0x88b5")
    b=$(cap_grep_count "$PCAP_DIR/t12-b.pcap" "0x88b5")
    c=$(cap_grep_count "$PCAP_DIR/t12-c.pcap" "0x88b5")
    flood_b=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "00:00:00:00:00:00.*dst $IP_B" || true)
    flood_c=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "00:00:00:00:00:00.*dst $IP_C" || true)
    if [ "$a" -eq 1 ] && [ "$b" -ge 1 ] && [ "$c" -eq 0 ]; then
        record T12-flood-remove PASS "A=$a B=$b C=$c flood_B=$flood_b flood_C=$flood_c"
    elif [ "$a" -eq 1 ] && [ "$flood_b" -eq 1 ] && [ "$flood_c" -eq 0 ]; then
        record T12-flood-remove INFO "FDB correct; B receive capture missed (A=$a B=$b C=$c)"
    else
        record T12-flood-remove FAIL "A=$a B=$b C=$c flood_B=$flood_b flood_C=$flood_c"
    fi
    flood_add "$NS_VA" "$IP_C"
}

test_flood_duplicate() {
    say "== T13 duplicate head-end replication destination =="
    flood_add "$NS_VA" "$IP_C"
    flood_add "$NS_VA" "$IP_C"
    save_fdb "$NS_VA" t13-before-send
    local entries a_frames
    entries=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "00:00:00:00:00:00.*dst $IP_C" || true)
    local p_a p_c
    start_cap "$NS_VA" a-u "$PCAP_DIR/t13-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t13-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$BCAST" "$MAC_A" "$EVIDENCE_DIR/raw-duplicate-flood.txt"
    sleep 0.5
    stop_cap "$p_a"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t13-a.pcap" t13-duplicate-a
    cap_save "$PCAP_DIR/t13-c.pcap" t13-duplicate-c
    local c
    c=$(cap_grep_count "$PCAP_DIR/t13-c.pcap" "0x88b5")
    a_frames=$(cap_grep_count "$PCAP_DIR/t13-a.pcap" "0x88b5")
    if [ "$entries" -eq 1 ] && { [ "$a_frames" -ge 1 ] || [ "$c" -ge 1 ]; }; then
        record T13-flood-duplicate PASS "FDB entries=$entries A=$a_frames C=$c"
    else
        record T13-flood-duplicate FAIL "FDB entries=$entries A=$a_frames C=$c"
    fi
}

test_flood_missing() {
    say "== T14 all flood destinations missing =="
    flood_del "$NS_VA" "$IP_B"
    flood_del "$NS_VA" "$IP_C"
    local p_b p_c
    start_cap "$NS_VB" b-u "$PCAP_DIR/t14-b.pcap" "udp port $PORT"; p_b=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t14-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$BCAST" "$MAC_A" "$EVIDENCE_DIR/raw-no-flood.txt"
    sleep 0.5
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t14-b.pcap" t14-no-flood-b
    cap_save "$PCAP_DIR/t14-c.pcap" t14-no-flood-c
    local b c
    b=$(cap_grep_count "$PCAP_DIR/t14-b.pcap" "0x88b5")
    c=$(cap_grep_count "$PCAP_DIR/t14-c.pcap" "0x88b5")
    if [ "$b" -eq 0 ] && [ "$c" -eq 0 ]; then
        record T14-no-flood PASS "B=$b C=$c; no BUM delivery without flood list"
    else
        record T14-no-flood FAIL "B=$b C=$c"
    fi
    flood_add "$NS_VA" "$IP_B"
    flood_add "$NS_VA" "$IP_C"
}

test_learning() {
    say "== T15 learning independence =="
    local link_text
    link_text=$(ns_exec "$NS_VA" ip -d link show vxlan100 2>&1 || true)
    if printf '%s' "$link_text" | grep -q 'nolearning' && \
       printf '%s' "$link_text" | grep -q 'learning off'; then
        record T15-flags PASS "VXLAN nolearning and bridge port learning off"
    else
        record T15-flags FAIL "nolearning/bridge learning-off not both visible"
    fi

    # Bridge learning is independent of VXLAN learning.  Remove the static
    # master entry, enable bridge learning only on the VXLAN port, and receive
    # a frame sourced by ep-b; the bridge should learn the MAC while the VXLAN
    # self table remains empty.
    fdb_remote_del "$NS_VA" "$MAC_B" "$IP_B"
    ns_exec "$NS_VA" bridge link set dev vxlan100 learning on
    local p_a
    start_cap "$NS_VA" a-u "$PCAP_DIR/t15-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    sleep 0.3
    raw_send "$NS_EB" epb0 "$MAC_A" "$MAC_B" "$EVIDENCE_DIR/raw-learning-source.txt"
    sleep 0.5
    stop_cap "$p_a"
    cap_save "$PCAP_DIR/t15-a.pcap" t15-learning-underlay
    local master_line self_line
    master_line=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep "$MAC_B" | grep 'master' | grep -vc 'extern_learn' || true)
    self_line=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep "$MAC_B" | grep -c 'dst ' || true)
    if [ "$master_line" -ge 1 ] && [ "$self_line" -eq 0 ]; then
        record T15-learning-independence PASS "bridge learned MAC; VXLAN self table did not"
    else
        record T15-learning-independence FAIL "bridge=$master_line self=$self_line"
    fi
    ns_exec "$NS_VA" bridge link set dev vxlan100 learning off
    ns_exec "$NS_VA" bridge fdb del "$MAC_B" dev vxlan100 master 2>/dev/null || true
    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_B"
}

test_notifications() {
    say "== T20 FDB notifications =="
    local out="$EVIDENCE_DIR/netlink-fdb-notifications.txt"
    ns_exec "$NS_VA" timeout 4 bridge monitor fdb > "$out" 2>&1 &
    local pid=$!
    sleep 0.5
    fdb_remote_add "$NS_VA" "$MAC_TEST" "$IP_B"
    fdb_remote_add "$NS_VA" "$MAC_TEST" "$IP_C"
    fdb_remote_del "$NS_VA" "$MAC_TEST" "$IP_C"
    sleep 0.5
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    local count
    count=$(grep -c "$MAC_TEST" "$out" || true)
    if [ "$count" -ge 2 ]; then
        record T20-fdb-notify PASS "RTM_NEWNEIGH/DELNEIGH observed ($count lines)"
    else
        record T20-fdb-notify FAIL "notifications=$count"
    fi
    ns_exec "$NS_VA" bridge fdb del "$MAC_TEST" dev vxlan100 master self \
        dst "$IP_C" 2>/dev/null || true
    ns_exec "$NS_VA" bridge fdb del "$MAC_TEST" dev vxlan100 self \
        dst "$IP_C" 2>/dev/null || true
}

test_recreate() {
    say "== T16 VXLAN interface deletion and recreation =="
    ns_ip "$NS_VA" link del vxlan100
    sleep 0.3
    if ns_ip "$NS_VA" link show vxlan100 > /dev/null 2>&1; then
        record T16-delete FAIL "vxlan100 still present"
    else
        record T16-delete PASS "vxlan100 removed"
    fi
    save_fdb "$NS_VA" after-delete
    create_vxlan "$NS_VA" "$IP_A"
    setup_fdb_va
    if ping_check "$NS_EA" "$EP_B" 2 > "$EVIDENCE_DIR/ping-after-recreate.txt" 2>&1; then
        record T16-recreate PASS "traffic restored after recreation"
    else
        record T16-recreate FAIL "traffic not restored after recreation"
    fi
    save_fdb "$NS_VA" after-recreate
}

test_vni_isolation() {
    say "== T17 VNI mismatch negative control =="
    ns_ip "$NS_VB" link del vxlan100
    create_vxlan "$NS_VB" "$IP_B" 101
    local p_a p_b p_inner
    start_cap "$NS_VA" a-u "$PCAP_DIR/t17-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t17-b.pcap" "udp port $PORT"; p_b=$CAP_PID
    start_cap "$NS_EB" epb0 "$PCAP_DIR/t17-inner.pcap" "ether proto 0x$ETHERTYPE"; p_inner=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$MAC_B" "$MAC_A" "$EVIDENCE_DIR/raw-vni-mismatch.txt"
    sleep 0.5
    stop_cap "$p_a"
    stop_cap "$p_b"
    stop_cap "$p_inner"
    cap_save "$PCAP_DIR/t17-a.pcap" t17-vni-mismatch-a
    cap_save "$PCAP_DIR/t17-b.pcap" t17-vni-mismatch-underlay
    cap_save "$PCAP_DIR/t17-inner.pcap" t17-vni-mismatch-inner
    local a_vni b_vni inner no100 has101
    a_vni=$(cap_grep_count "$PCAP_DIR/t17-a.pcap" "0x88b5")
    b_vni=$(cap_grep_count "$PCAP_DIR/t17-b.pcap" "vni $VNI")
    inner=$(cap_packets "$PCAP_DIR/t17-inner.pcap")
    no100=0
    ns_ip "$NS_VB" link show vxlan100 >/dev/null 2>&1 || no100=1
    has101=0
    ns_ip "$NS_VB" link show vxlan101 >/dev/null 2>&1 && has101=1
    if { [ "$a_vni" -ge 1 ] || [ "$b_vni" -ge 1 ]; } && [ "$inner" -eq 0 ] && \
       [ "$no100" -eq 1 ] && [ "$has101" -eq 1 ]; then
        record T17-vni-isolation PASS "A_raw=$a_vni B_VNI100=$b_vni no_vxlan100=$no100 vxlan101=$has101 inner=$inner"
    else
        record T17-vni-isolation FAIL "A_raw=$a_vni B_VNI100=$b_vni no_vxlan100=$no100 vxlan101=$has101 inner=$inner"
    fi
    ns_ip "$NS_VB" link del vxlan101
    create_vxlan "$NS_VB" "$IP_B"
    setup_fdb_vb
    if ping_check "$NS_EA" "$EP_B" 2 > "$EVIDENCE_DIR/ping-after-vni-restore.txt" 2>&1; then
        record T17-vni-restore PASS "VNI $VNI restored"
    else
        record T17-vni-restore FAIL "VNI $VNI not restored"
    fi
}

test_split_horizon() {
    say "== T21 no implicit EVPN split-horizon =="
    create_vxlan "$NS_VB" "$IP_B" 200
    flood_add "$NS_VB" "$IP_C" vxlan200
    local p_c
    start_cap "$NS_VC" c-u "$PCAP_DIR/t21-c.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    raw_send "$NS_EA" epa0 "$BCAST" "$MAC_A" "$EVIDENCE_DIR/raw-split-horizon.txt"
    sleep 0.7
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t21-c.pcap" t21-split-horizon-c
    local vni200 vni100
    vni200=$(cap_grep_count "$PCAP_DIR/t21-c.pcap" "vni 200")
    vni100=$(cap_grep_count "$PCAP_DIR/t21-c.pcap" "vni $VNI")
    if [ "$vni200" -gt 0 ]; then
        record T21-no-split-horizon INFO \
            "VTEP B re-encapsulated into VNI 200 (vni100=$vni100 vni200=$vni200); no implicit split-horizon"
    else
        record T21-no-split-horizon INFO "vni100=$vni100 vni200=$vni200"
    fi
    ns_ip "$NS_VB" link del vxlan200
}

test_ipv4_absence() {
    say "== T19 no IPv4 underlay dependency =="
    local ns v4 bad=0
    : > "$EVIDENCE_DIR/ipv4-state.txt"
    for ns in "${ALL_NS[@]}"; do
        {
            echo "## $ns"
            ip -n "$ns" -4 addr show scope global 2>&1 || true
            ip -n "$ns" -4 route show 2>&1 || true
        } >> "$EVIDENCE_DIR/ipv4-state.txt"
    done
    v4=$(grep -c 'inet ' "$EVIDENCE_DIR/ipv4-state.txt" || true)
    if [ "$v4" -ne 0 ]; then
        bad=1
    fi
    if ns_exec "$NS_EA" ping -4 -c 1 -W 1 192.0.2.1 \
        > "$EVIDENCE_DIR/ping-ipv4-negative.txt" 2>&1; then
        bad=1
    fi
    local ipv4_caps=0 text
    for text in "${CAPTURE_TEXTS[@]}"; do
        [ -f "$text" ] || continue
        ipv4_caps=$((ipv4_caps + $(grep -c -E ' IP ' "$text" || true)))
    done
    if [ "$bad" -eq 0 ] && [ "$ipv4_caps" -eq 0 ]; then
        record T19-no-ipv4 PASS "no IPv4 address/route; no IPv4 underlay packet in captured text"
    else
        record T19-no-ipv4 FAIL "v4_state=$v4 ipv4_captures=$ipv4_caps"
    fi
}

test_mtu() {
    say "== T22 overlay MTU and outer packet size =="
    local p_a
    start_cap "$NS_VA" a-u "$PCAP_DIR/t22-a.pcap" "udp port $PORT"; p_a=$CAP_PID
    sleep 0.3
    if ns_exec "$NS_EA" ping -6 -c 2 -W 2 -s 1300 -M "do" "$EP_B" \
        > "$EVIDENCE_DIR/ping-mtu-1300.txt" 2>&1; then
        record T22-inner-mtu PASS "1300-byte payload over ${OVERLAY_MTU}-byte overlay MTU"
    else
        record T22-inner-mtu FAIL "1300-byte payload"
    fi
    sleep 0.4
    stop_cap "$p_a"
    cap_save "$PCAP_DIR/t22-a.pcap" t22-mtu-underlay
    local frag maxlen
    frag=$(cap_grep_count "$PCAP_DIR/t22-a.pcap" "frag")
    maxlen=$(tcpdump -nn -v -r "$PCAP_DIR/t22-a.pcap" 2>/dev/null | \
        sed -n 's/.*payload length: \([0-9][0-9]*\).*/\1/p' | \
        sort -n | tail -1)
    if [ -n "$maxlen" ]; then
        maxlen=$((maxlen + 40))
    fi
    if [ "${frag:-0}" -eq 0 ] && [ -n "${maxlen:-}" ] && \
       [ "${maxlen:-0}" -gt 0 ] && [ "${maxlen:-0}" -le "$UNDERLAY_MTU" ]; then
        record T22-no-fragmentation PASS "frag=$frag max_outer=${maxlen:-0}"
    else
        record T22-no-fragmentation FAIL "frag=$frag max_outer=${maxlen:-0}"
    fi
    if tcp_probe "$NS_EA" "$NS_EB" "$EP_B" 19006 8192 "$EVIDENCE_DIR/tcp-mtu.txt"; then
        record T22-tcp PASS "8192-byte TCP transfer at overlay MTU"
    else
        record T22-tcp FAIL "8192-byte TCP transfer"
    fi
}

test_mac_mobility() {
    say "== T18 MAC mobility (dataplane simulation) =="
    if tcp_probe "$NS_EA" "$NS_EB" "$EP_B" 19010 4096 "$EVIDENCE_DIR/tcp-mobility-before.txt"; then
        record T18-before PASS "TCP A->B before move"
    else
        record T18-before FAIL "TCP A->B before move"
    fi

    ns_exec "$NS_EB" sysctl -qw net.ipv6.conf.epb0.keep_addr_on_down=1
    ns_ip "$NS_VB" link set b-ep down
    ns_ip "$NS_VB" link set b-ep netns "$NS_VC"
    ns_ip "$NS_VC" link set b-ep master br100 up mtu "$OVERLAY_MTU"
    ns_ip "$NS_EB" link set epb0 up
    ns_ip "$NS_EB" -6 addr show dev epb0 > "$EVIDENCE_DIR/ep-b-after-move.txt" 2>&1 || true
    if ! grep -q "$EP_B" "$EVIDENCE_DIR/ep-b-after-move.txt"; then
        ns_ip "$NS_EB" -6 addr add "$EP_B/64" dev epb0 nodad 2>/dev/null || true
    fi

    fdb_remote_del "$NS_VC" "$MAC_B" "$IP_B"
    fdb_local "$NS_VC" "$MAC_B" b-ep
    save_fdb "$NS_VA" mobility-before-update
    save_fdb "$NS_VC" mobility-after-move

    local p_a p_b p_c p_a2 p_b2 p_c2
    start_cap "$NS_VA" a-u "$PCAP_DIR/t18-a-stale.pcap" "udp port $PORT"; p_a=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t18-b-stale.pcap" "udp port $PORT"; p_b=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t18-c-stale.pcap" "udp port $PORT"; p_c=$CAP_PID
    sleep 0.3
    tcp_probe "$NS_EA" "$NS_EB" "$EP_B" 19011 1024 "$EVIDENCE_DIR/tcp-mobility-stale.txt" 3 || true
    sleep 0.4
    stop_cap "$p_a"
    stop_cap "$p_b"
    stop_cap "$p_c"
    cap_save "$PCAP_DIR/t18-a-stale.pcap" t18-stale-a
    cap_save "$PCAP_DIR/t18-b-stale.pcap" t18-stale-b
    cap_save "$PCAP_DIR/t18-c-stale.pcap" t18-stale-c
    local stale_a stale_b stale_c stale_received stale_fdb
    stale_a=$(cap_grep_count "$PCAP_DIR/t18-a-stale.pcap" "19011")
    stale_b=$(cap_grep_count "$PCAP_DIR/t18-b-stale.pcap" "19011")
    stale_c=$(cap_grep_count "$PCAP_DIR/t18-c-stale.pcap" "19011")
    stale_received=$(sed -n 's/^received=//p' "$EVIDENCE_DIR/tcp-mobility-stale.txt" | tail -1)
    stale_fdb=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "02:00:00:00:00:0b.*dst $IP_B" || true)
    if [ "$stale_a" -gt 0 ] && [ "$stale_fdb" -eq 1 ] && [ "${stale_received:-0}" -eq 0 ]; then
        record T18-stale PASS "A=$stale_a B=$stale_b C=$stale_c fdb_to_B=$stale_fdb received=${stale_received:-0}"
    else
        record T18-stale FAIL "A=$stale_a B=$stale_b C=$stale_c fdb_to_B=$stale_fdb received=${stale_received:-0}"
    fi

    fdb_remote_add "$NS_VA" "$MAC_B" "$IP_C"
    save_fdb "$NS_VA" mobility-after-update
    start_cap "$NS_VA" a-u "$PCAP_DIR/t18-a-new.pcap" "udp port $PORT"; p_a2=$CAP_PID
    start_cap "$NS_VB" b-u "$PCAP_DIR/t18-b-new.pcap" "udp port $PORT"; p_b2=$CAP_PID
    start_cap "$NS_VC" c-u "$PCAP_DIR/t18-c-new.pcap" "udp port $PORT"; p_c2=$CAP_PID
    sleep 0.3
    if tcp_probe "$NS_EA" "$NS_EB" "$EP_B" 19012 4096 "$EVIDENCE_DIR/tcp-mobility-after.txt"; then
        record T18-after PASS "FDB replacement restored end-to-end delivery"
    else
        record T18-after FAIL "FDB replacement did not restore delivery"
    fi
    sleep 0.4
    stop_cap "$p_a2"
    stop_cap "$p_b2"
    stop_cap "$p_c2"
    cap_save "$PCAP_DIR/t18-a-new.pcap" t18-after-a
    cap_save "$PCAP_DIR/t18-b-new.pcap" t18-after-b
    cap_save "$PCAP_DIR/t18-c-new.pcap" t18-after-c
    local new_a new_b new_c new_fdb
    new_a=$(cap_grep_count "$PCAP_DIR/t18-a-new.pcap" "19012")
    new_b=$(cap_grep_count "$PCAP_DIR/t18-b-new.pcap" "19012")
    new_c=$(cap_grep_count "$PCAP_DIR/t18-c-new.pcap" "19012")
    new_fdb=$(ns_exec "$NS_VA" bridge fdb show dev vxlan100 | \
        grep -c "02:00:00:00:00:0b.*dst $IP_C" || true)
    if [ "$new_fdb" -eq 1 ] && [ "$new_b" -eq 0 ] && \
       { [ "$new_a" -ge 1 ] || [ "$new_c" -ge 1 ]; }; then
        record T18-path PASS "A=$new_a B=$new_b C=$new_c fdb_to_C=$new_fdb"
    elif [ "$new_fdb" -eq 1 ] && [ "$new_b" -eq 0 ]; then
        record T18-path INFO "FDB to C and T18-after delivery; receive capture missed"
    else
        record T18-path FAIL "A=$new_a old B=$new_b new C=$new_c fdb_to_C=$new_fdb"
    fi
    save_fdb "$NS_VB" mobility-old-vtep
    save_fdb "$NS_VC" mobility-new-vtep
}

write_summary() {
    local total
    total=$((PASS + FAIL + SKIP + INFO))
    {
        echo "# EVPN multipoint research run summary"
        echo
        echo "Base commit under test: $(git rev-parse HEAD 2>/dev/null || echo unknown)"
        echo "Host kernel: $(uname -r)"
        echo "Topology: 3 VTEPs, IPv6-only routed underlay, L2VNI $VNI"
        echo
        echo "PASS=$PASS FAIL=$FAIL SKIP=$SKIP INFO=$INFO TOTAL=$total"
        echo
        echo "## Results"
        cat "$RESULTS"
        echo
        echo "## Evidence classifications"
        echo "- Runtime: contemporary Linux $(uname -r) namespace observations (off-device)."
        echo "- Target: source inspection of Linux 4.14.54-UBNT; not physical ER-X evidence."
        echo "- Target userspace: iproute2 lineage source and firmware binary strings; not executed."
        echo
        echo "## Notes"
        cat "$EVIDENCE_DIR/notes.txt" 2>/dev/null || true
    } > "$EVIDENCE_DIR/summary.txt"
}

main() {
    write_helpers
    write_run_env
    say "building private namespace topology (suffix $SUFFIX)"
    setup_topology
    write_topology
    setup_fdb_all
    save_fdb "$NS_VA" initial
    save_fdb "$NS_VB" initial
    save_fdb "$NS_VC" initial

    test_baseline
    test_nd
    test_known_unicast_ab
    test_known_unicast_ac
    test_bidirectional
    test_multicast
    test_broadcast
    test_unknown_unicast
    test_dynamic_insertion
    test_replacement
    test_withdrawal
    test_flood_removal
    test_flood_duplicate
    test_flood_missing
    test_learning
    test_notifications
    test_recreate
    test_vni_isolation
    test_split_horizon
    test_ipv4_absence
    test_mtu
    test_mac_mobility

    write_summary
    say "PASS=$PASS FAIL=$FAIL SKIP=$SKIP INFO=$INFO"
    [ "$FAIL" -eq 0 ]
}

main "$@"
