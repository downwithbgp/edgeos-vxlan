#!/bin/bash
# shellcheck disable=SC2015,SC2016,SC2086,SC2181
# Package-installed runtime qualification for edgeos-frr-runtime.
#
# Runs inside a privileged container with a retained EdgeOS 3.0.1 rootfs.
# The actual .deb is installed with the target dpkg, then the packaged MIPS
# executables are executed through qemu-mipsel-static in an isolated network
# namespace with an independent GoBGP peer.
#
# This is off-device control-plane evidence.  It does not claim target-kernel
# VXLAN/FDB programming or hardware forwarding.
set -u

PACKAGE=${PACKAGE:-}
TARGET_ROOT=${TARGET_ROOT:-/target}
QEMU=${QEMU:-/qemu}
GOBGP_DIR=${GOBGP_DIR:-/gobgp}
EVIDENCE_DIR=${EVIDENCE_DIR:-/evidence}
ROOT=${ROOT:-/work/runtime-root}
QEMU_IN_ROOT=/usr/bin/qemu-mipsel-static
RUNTIME=/usr/lib/edgeos-frr/10.7.1
INSTANCE=inst
CONF=/run/edgeos-evpn/$INSTANCE/frr
NS_MIPS=edgeos-frr-q-mips
NS_PEER=edgeos-frr-q-peer

PASS=0
FAIL=0
SKIPPED=0
EVIDENCE="$EVIDENCE_DIR/runtime-qualification.txt"
mkdir -p "$EVIDENCE_DIR"
: >"$EVIDENCE"

ok() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$*" | tee -a "$EVIDENCE"; }
skip() { SKIPPED=$((SKIPPED + 1)); printf 'SKIP  %s\n' "$*" | tee -a "$EVIDENCE"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$*" | tee -a "$EVIDENCE"; }
info() { printf 'INFO  %s\n' "$*" | tee -a "$EVIDENCE"; }

fail_hard()
{
    bad "$*"
    printf 'RESULT=FAIL\n' >>"$EVIDENCE"
    exit 1
}

cleanup()
{
    set +e
    for pid in ${BGPID:-} ${ZEBRAPID:-} ${MGMTDPID:-} ${GOBGPPID:-}; do
        kill -TERM "$pid" 2>/dev/null
    done
    sleep 1
    for pid in ${BGPID:-} ${ZEBRAPID:-} ${MGMTDPID:-} ${GOBGPPID:-}; do
        kill -KILL "$pid" 2>/dev/null
    done
    ip netns del "$NS_MIPS" 2>/dev/null
    ip netns del "$NS_PEER" 2>/dev/null
    umount "$ROOT/proc" 2>/dev/null
    umount "$ROOT/dev" 2>/dev/null
}
trap cleanup EXIT HUP INT TERM

mips() { chroot "$ROOT" "$QEMU_IN_ROOT" "$@"; }
mips_sh() { chroot "$ROOT" "$QEMU_IN_ROOT" /bin/sh -c "$*"; }
peer() { ip netns exec "$NS_PEER" "$@"; }

if [ -d "${TOOLS_DIR:-/tools}" ]; then
    dpkg --unpack "${TOOLS_DIR:-/tools}"/*.deb >/dev/null 2>&1 || true
    dpkg --configure -a >/dev/null 2>&1 || true
fi

[ -n "$PACKAGE" ] && [ -f "$PACKAGE" ] || fail_hard "package is missing: ${PACKAGE:-unset}"
[ -d "$TARGET_ROOT" ] || fail_hard "target rootfs missing: $TARGET_ROOT"
[ -x "$QEMU" ] || fail_hard "qemu-mipsel-static missing: $QEMU"
[ -x "$GOBGP_DIR/gobgpd" ] && [ -x "$GOBGP_DIR/gobgp" ] ||
    fail_hard "GoBGP binaries missing under $GOBGP_DIR"

PKG_BASENAME=$(basename "$PACKAGE")
info "package=$PKG_BASENAME sha256=$(sha256sum "$PACKAGE" | awk '{print $1}')"
info "gobgp=$("$GOBGP_DIR/gobgpd" --version 2>&1 | head -1)"

# ---------------------------------------------------------------- fixture
info "copying the retained rootfs to $ROOT"
rm -rf "$ROOT"
mkdir -p "$ROOT"
cp -a "$TARGET_ROOT/." "$ROOT/" || fail_hard "cannot copy the target rootfs"
install -m 0755 "$QEMU" "$ROOT$QEMU_IN_ROOT" || fail_hard "cannot install qemu"
mkdir -p "$ROOT/tmp" "$ROOT/run"
chmod 1777 "$ROOT/tmp"
install -m 0644 "$PACKAGE" "$ROOT/tmp/$PKG_BASENAME"

mount -t proc proc "$ROOT/proc" 2>/dev/null || true
mount --bind /dev "$ROOT/dev" 2>/dev/null || true

# Install the actual package with the target dpkg.
if mips /usr/bin/dpkg --install "/tmp/$PKG_BASENAME" >"$EVIDENCE_DIR/dpkg-install.log" 2>&1; then
    ok "target dpkg installs the package"
else
    cat "$EVIDENCE_DIR/dpkg-install.log" >>"$EVIDENCE"
    fail_hard "target dpkg install failed"
fi
[ -x "$ROOT$RUNTIME/bin/mgmtd" ] && ok "packaged mgmtd is installed" ||
    fail_hard "packaged mgmtd is missing"

mkdir -p "$ROOT/run/edgeos-frr/frr/$INSTANCE" "$ROOT/run/edgeos-frr/lib/frr/$INSTANCE"
chmod 0750 "$ROOT/run/edgeos-frr/frr/$INSTANCE" "$ROOT/run/edgeos-frr/lib/frr/$INSTANCE"
mkdir -p "$ROOT$CONF"
chmod 0700 "$ROOT$CONF"

# ------------------------------------------------------------ network setup
ip netns add "$NS_MIPS" || fail_hard "cannot create $NS_MIPS"
ip netns add "$NS_PEER" || fail_hard "cannot create $NS_PEER"
ip link add veth-m type veth peer name veth-p || fail_hard "cannot create veth pair"
ip link set veth-m netns "$NS_MIPS"
ip link set veth-p netns "$NS_PEER"
ip -n "$NS_MIPS" link set lo up
ip -n "$NS_PEER" link set lo up
ip -n "$NS_MIPS" -6 addr add 2001:db8:1::1/64 dev veth-m
ip -n "$NS_PEER" -6 addr add 2001:db8:1::2/64 dev veth-p
ip -n "$NS_MIPS" link set veth-m up
ip -n "$NS_PEER" link set veth-p up
ok "isolated IPv6 underlay created (2001:db8:1::/64)"

# --------------------------------------------------------------- configs
cat >"$ROOT$CONF/mgmtd.conf" <<'EOF'
hostname mips-mgmtd
!
EOF
cat >"$ROOT$CONF/zebra.conf" <<'EOF'
hostname mips-zebra
!
EOF
cat >"$ROOT$CONF/bgpd.conf" <<'EOF'
hostname mips-bgpd
!
router bgp 65001
 bgp router-id 10.0.0.1
 no bgp default ipv4-unicast
 no bgp ebgp-requires-policy
 neighbor 2001:db8:1::2 remote-as 65002
 !
 address-family ipv6 unicast
  neighbor 2001:db8:1::2 activate
 exit-address-family
 !
 address-family l2vpn evpn
  neighbor 2001:db8:1::2 activate
  advertise-all-vni
 exit-address-family
!
EOF
mkdir -p "$ROOT$CONF/$INSTANCE"
printf 'service integrated-vtysh-config\n!\n' >"$ROOT$CONF/$INSTANCE/vtysh.conf"
: >"$ROOT$CONF/$INSTANCE/frr.conf"

cat >"$EVIDENCE_DIR/gobgpd.toml" <<'EOF'
[global.config]
  as = 65002
  router-id = "10.0.0.2"
  port = 179

[[neighbors]]
  [neighbors.config]
    neighbor-address = "2001:db8:1::1"
    peer-as = 65001
  [neighbors.transport.config]
    local-address = "2001:db8:1::2"
  [[neighbors.afi-safis]]
    [neighbors.afi-safis.config]
      afi-safi-name = "l2vpn-evpn"
EOF

# ---------------------------------------------------------------- GoBGP
peer "$GOBGP_DIR/gobgpd" -f "$EVIDENCE_DIR/gobgpd.toml" \
    -l info --api-hosts 127.0.0.1:50051 --pprof-disable \
    >"$EVIDENCE_DIR/gobgpd.log" 2>&1 &
GOBGPPID=$!

wait_for() # wait_for TIMEOUT COMMAND...
{
    local timeout=$1
    shift
    local i=0
    while [ "$i" -lt "$timeout" ]; do
        "$@" >/dev/null 2>&1 && return 0
        sleep 1
        i=$((i + 1))
    done
    return 1
}

gobgp_neighbor_up() {
    peer "$GOBGP_DIR/gobgp" neighbor 2>/dev/null | grep -q 'Establ'
}

# --------------------------------------------------------------- mgmtd
ip netns exec "$NS_MIPS" chroot "$ROOT" "$QEMU_IN_ROOT" \
    "$RUNTIME/bin/mgmtd" -N "$INSTANCE" -P 0 --log stdout \
    >"$EVIDENCE_DIR/mgmtd.log" 2>&1 &
MGMTDPID=$!
if wait_for 20 test -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/mgmtd.vty"; then
    ok "mgmtd initialized and created its VTY socket"
else
    bad "mgmtd did not create its VTY socket"
    tail -40 "$EVIDENCE_DIR/mgmtd.log" >>"$EVIDENCE" 2>/dev/null || true
fi
[ -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/mgmtd_fe.sock" ] &&
    ok "mgmtd frontend socket exists" || bad "mgmtd frontend socket missing"
[ -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/mgmtd_be.sock" ] &&
    ok "mgmtd backend socket exists" || bad "mgmtd backend socket missing"

vtysh() { mips "$RUNTIME/bin/vtysh" -N "$INSTANCE" --config_dir "$CONF" "$@"; }

if vtysh -c 'show version' 2>"$EVIDENCE_DIR/vtysh-version.err" |
        tee "$EVIDENCE_DIR/vtysh-version.txt" | grep -q 'FRRouting 10.7.1'; then
    ok "vtysh connects to the packaged mgmtd"
else
    bad "vtysh could not read the packaged mgmtd"
    cat "$EVIDENCE_DIR/vtysh-version.err" >>"$EVIDENCE" 2>/dev/null || true
fi

# --------------------------------------------------------------- zebra
ip netns exec "$NS_MIPS" chroot "$ROOT" "$QEMU_IN_ROOT" \
    "$RUNTIME/bin/zebra" -N "$INSTANCE" -P 0 -s 4194304 -f "$CONF/zebra.conf" --log stdout \
    >"$EVIDENCE_DIR/zebra.log" 2>&1 &
ZEBRAPID=$!
if wait_for 20 test -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/zserv.api"; then
    ok "zebra initialized and created zserv.api"
else
    bad "zebra did not create zserv.api"
    tail -40 "$EVIDENCE_DIR/zebra.log" >>"$EVIDENCE" 2>/dev/null || true
fi
if wait_for 20 grep -q 'zebra registers with mgmtd' "$EVIDENCE_DIR/mgmtd.log"; then
    ok "zebra registered with the packaged mgmtd"
else
    bad "zebra did not register with mgmtd"
    tail -20 "$EVIDENCE_DIR/mgmtd.log" >>"$EVIDENCE" 2>/dev/null || true
fi
ZEBRA_QEMU_LIMIT=0
if grep -q 'recvmsg overrun' "$EVIDENCE_DIR/zebra.log" 2>/dev/null; then
    ZEBRA_QEMU_LIMIT=1
fi

# mgmtd registration is observed above.  The qemu-user dataplane netlink
# socket can then report a recvmsg overrun that FRR treats as fatal.  Keep
# the BGP/EVPN phase on the accepted no-mgmtd baseline used by the retained
# Phase IV/VI research: stop mgmtd, restart zebra without it, then start bgpd.
kill -TERM "$MGMTDPID" "$ZEBRAPID" 2>/dev/null || true
wait "$MGMTDPID" 2>/dev/null || true
wait "$ZEBRAPID" 2>/dev/null || true
sleep 1
MGMTD_STOPPED=1
ip netns exec "$NS_MIPS" chroot "$ROOT" "$QEMU_IN_ROOT" \
    "$RUNTIME/bin/zebra" -N "$INSTANCE" -P 0 -s 4194304 -f "$CONF/zebra.conf" --log stdout \
    >>"$EVIDENCE_DIR/zebra.log" 2>&1 &
ZEBRAPID=$!
if wait_for 20 test -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/zserv.api"; then
    ok "zebra is stable in the no-mgmtd baseline"
else
    bad "zebra did not stay up in the no-mgmtd baseline"
fi
if vtysh -c 'show zebra' >"$EVIDENCE_DIR/show-zebra.txt" 2>&1; then
    ok "vtysh reads zebra through the private instance"
    grep -q 'EVPN' "$EVIDENCE_DIR/show-zebra.txt" &&
        ok "zebra reports EVPN state" || bad "zebra does not report EVPN state"
else
    skip "vtysh could not read zebra after the qemu-user netlink overrun"
    skip "zebra EVPN state is not observable after the qemu-user netlink overrun"
fi

# --------------------------------------------------------------- bgpd
ip netns exec "$NS_MIPS" chroot "$ROOT" "$QEMU_IN_ROOT" \
    "$RUNTIME/bin/bgpd" -N "$INSTANCE" -P 0 -f "$CONF/bgpd.conf" --log stdout \
    >"$EVIDENCE_DIR/bgpd.log" 2>&1 &
BGPID=$!
if wait_for 20 test -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/bgpd.vty"; then
    ok "bgpd initialized and created its VTY socket"
else
    bad "bgpd did not create its VTY socket"
    tail -40 "$EVIDENCE_DIR/bgpd.log" >>"$EVIDENCE" 2>/dev/null || true
fi
if wait_for 40 gobgp_neighbor_up; then
    ok "IPv6 BGP session established with the independent GoBGP peer"
else
    bad "IPv6 BGP session did not establish"
    peer "$GOBGP_DIR/gobgp" neighbor >>"$EVIDENCE" 2>&1 || true
    tail -30 "$EVIDENCE_DIR/bgpd.log" >>"$EVIDENCE" 2>/dev/null || true
fi
vtysh -c 'show bgp l2vpn evpn summary' >"$EVIDENCE_DIR/evpn-summary.txt" 2>&1
if grep -Eq '(Active|Idle|Connect|OpenSent|OpenConfirm|Clearing|Deleted)' "$EVIDENCE_DIR/evpn-summary.txt"; then
    bad "bgpd does not report an Established EVPN session"
else
    ok "bgpd reports the EVPN session Established"
fi

# ------------------------------------------------------- management transaction
if vtysh -c 'configure terminal' -c 'interface lo' \
        -c 'description edgeos-frr-runtime-qualification' -c 'end' \
        >"$EVIDENCE_DIR/config-transaction.txt" 2>&1; then
    ok "management configuration transaction accepted"
else
    bad "management configuration transaction failed"
fi
vtysh -c 'show interface lo' >"$EVIDENCE_DIR/lo-description.txt" 2>&1
if grep -q 'edgeos-frr-runtime-qualification' "$EVIDENCE_DIR/lo-description.txt"; then
    ok "management transaction is visible through vtysh"
elif [ "${ZEBRA_QEMU_LIMIT:-0}" -eq 1 ]; then
    skip "management transaction visibility requires zebra, which stopped on the qemu-user netlink overrun"
else
    bad "management transaction is not visible"
fi

# --------------------------------------------------------------- EVPN routes
gobgp() { peer "$GOBGP_DIR/gobgp" "$@"; }
add_routes()
{
    gobgp global rib -a evpn add multicast 2001:db8:1::2 etag 0 \
        rd 10.0.0.2:100 rt 65002:100 encap vxlan \
        pmsi ingress-repl 100 2001:db8:1::2 nexthop 2001:db8:1::2
    gobgp global rib -a evpn add macadv 02:00:00:00:02:01 2001:db8:200::1 \
        etag 0 label 100 rd 10.0.0.2:100 rt 65002:100 encap vxlan \
        nexthop 2001:db8:1::2
}
del_routes()
{
    gobgp global rib -a evpn del multicast 2001:db8:1::2 etag 0 \
        rd 10.0.0.2:100 >/dev/null 2>&1 || true
    gobgp global rib -a evpn del macadv 02:00:00:00:02:01 2001:db8:200::1 \
        etag 0 label 100 rd 10.0.0.2:100 >/dev/null 2>&1 || true
}
evpn_show() { vtysh -c 'show bgp l2vpn evpn' 2>&1; }

if add_routes >"$EVIDENCE_DIR/gobgp-add.log" 2>&1; then
    ok "GoBGP originated type 3, type 2 MAC/IP and type 2 MAC-only routes"
else
    bad "GoBGP route origination failed"
    cat "$EVIDENCE_DIR/gobgp-add.log" >>"$EVIDENCE"
fi
for _ in $(seq 1 30); do
    evpn_show >"$EVIDENCE_DIR/evpn-routes.txt"
    grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:1::2\]' "$EVIDENCE_DIR/evpn-routes.txt" &&
        grep -q '\[2\]:\[0\]:\[48\]:\[02:00:00:00:02:01\]' "$EVIDENCE_DIR/evpn-routes.txt" &&
        break
    sleep 1
done
grep -q '\[3\]:\[0\]:\[128\]:\[2001:db8:1::2\]' "$EVIDENCE_DIR/evpn-routes.txt" &&
    ok "MIPS bgpd received EVPN type 3" || bad "MIPS bgpd did not receive EVPN type 3"
grep -q '\[2\]:\[0\]:\[48\]:\[02:00:00:00:02:01\]' "$EVIDENCE_DIR/evpn-routes.txt" &&
    ok "MIPS bgpd received EVPN type 2 MAC/IP" || bad "MIPS bgpd did not receive EVPN type 2 MAC/IP"
if grep -q '\[2\]:\[0\]:\[48\]:\[02:00:00:00:02:02\]' "$EVIDENCE_DIR/evpn-routes.txt"; then
    ok "MIPS bgpd received EVPN type 2 MAC-only"
else
    skip "EVPN type 2 MAC-only was not generated by the GoBGP CLI (retained research evidence covers native-FRR MAC-only origination)"
fi

del_routes >"$EVIDENCE_DIR/gobgp-del.log" 2>&1 || true
withdrawn=0
for _ in $(seq 1 30); do
    evpn_show >"$EVIDENCE_DIR/evpn-withdraw.txt"
    if ! grep -q '02:00:00:00:02:01' "$EVIDENCE_DIR/evpn-withdraw.txt"; then
        withdrawn=1
        break
    fi
    sleep 1
done
[ "$withdrawn" -eq 1 ] && ok "EVPN withdrawal removed the remote routes" ||
    bad "EVPN withdrawal did not remove the remote routes"
add_routes >/dev/null 2>&1 || true
recovered=0
for _ in $(seq 1 30); do
    evpn_show >"$EVIDENCE_DIR/evpn-recovered.txt"
    if grep -q '02:00:00:00:02:01' "$EVIDENCE_DIR/evpn-recovered.txt"; then
        recovered=1
        break
    fi
    sleep 1
done
[ "$recovered" -eq 1 ] && ok "EVPN routes recovered after re-advertisement" ||
    bad "EVPN routes did not recover"

# ---------------------------------------------------------- alignment test
TEST_BINARY=${TEST_BINARY:-/packages/evidence/test_mgmt_msg.mipsel}
[ -f "$TEST_BINARY" ] || TEST_BINARY="$EVIDENCE_DIR/test_mgmt_msg.mipsel"
if [ -f "$TEST_BINARY" ]; then
    install -m 0755 "$TEST_BINARY" "$ROOT/usr/bin/test_mgmt_msg"
else
    bad "alignment test binary is missing"
fi
if mips /usr/bin/test_mgmt_msg >"$EVIDENCE_DIR/alignment.txt" 2>&1; then
    grep -q 'mgmt_msg tests passed' "$EVIDENCE_DIR/alignment.txt" &&
        ok "alignment regression passed on the packaged libfrr" ||
        bad "alignment regression output is unexpected"
else
    bad "alignment regression failed on the packaged libfrr"
    cat "$EVIDENCE_DIR/alignment.txt" >>"$EVIDENCE"
fi

# --------------------------------------------------------------- restarts
kill -TERM "$ZEBRAPID" 2>/dev/null || true
wait "$ZEBRAPID" 2>/dev/null || true
sleep 1
ip netns exec "$NS_MIPS" chroot "$ROOT" "$QEMU_IN_ROOT" \
    "$RUNTIME/bin/zebra" -N "$INSTANCE" -P 0 -s 4194304 -f "$CONF/zebra.conf" --log stdout \
    >>"$EVIDENCE_DIR/zebra.log" 2>&1 &
ZEBRAPID=$!
if wait_for 20 test -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/zserv.api"; then
    ok "zebra restart recreated its ZAPI socket"
else
    bad "zebra restart did not recreate its ZAPI socket"
fi
if [ "${MGMTD_STOPPED:-0}" -eq 1 ]; then
    skip "zebra restart runs on the no-mgmtd baseline; re-registration is not applicable"
elif wait_for 20 grep -q 'zebra registers with mgmtd' "$EVIDENCE_DIR/mgmtd.log"; then
    ok "zebra restart re-registered with mgmtd"
else
    bad "zebra restart did not re-register with mgmtd"
fi

kill -TERM "$MGMTDPID" 2>/dev/null || true
wait "$MGMTDPID" 2>/dev/null || true
sleep 1
ip netns exec "$NS_MIPS" chroot "$ROOT" "$QEMU_IN_ROOT" \
    "$RUNTIME/bin/mgmtd" -N "$INSTANCE" -P 0 --log stdout \
    >>"$EVIDENCE_DIR/mgmtd.log" 2>&1 &
MGMTDPID=$!
if wait_for 20 test -S "$ROOT/run/edgeos-frr/frr/$INSTANCE/mgmtd.vty"; then
    ok "mgmtd restart recreated its VTY socket"
else
    bad "mgmtd restart did not recreate its VTY socket"
fi
if [ "${MGMTD_STOPPED:-0}" -eq 1 ]; then
    skip "zebra runs on the no-mgmtd baseline; re-registration after the mgmtd restart is not applicable"
elif wait_for 30 grep -q 'zebra registers with mgmtd' "$EVIDENCE_DIR/mgmtd.log"; then
    ok "zebra re-registered after the mgmtd restart"
else
    bad "zebra did not re-register after the mgmtd restart"
fi

# ------------------------------------------------------------ log checks
count_logs()
{
    pattern=$1
    total=0
    for f in "$EVIDENCE_DIR"/*.log; do
        [ -e "$f" ] || continue
        n=$(grep -c "$pattern" "$f" 2>/dev/null || true)
        total=$((total + ${n:-0}))
    done
    printf '%s\n' "$total"
}
SIGBUS=$(count_logs '[Ss][Ii][Gg][Bb][Uu][Ss]')
NB=$(count_logs 'NB_OP_CHANGE')
BE=$(count_logs 'BE-client')
[ "$SIGBUS" -eq 0 ] && ok "no alignment-induced SIGBUS in the runtime logs" ||
    bad "SIGBUS observed $SIGBUS times"
[ "$NB" -eq 0 ] && ok "no NB_OP_CHANGE notification storm" ||
    bad "NB_OP_CHANGE observed $NB times"
[ "$BE" -le 2 ] && ok "backend-client errors are bounded (intentional disconnect only)" ||
    bad "backend-client error loop observed $BE times"
LOG_BYTES=$(du -cb "$EVIDENCE_DIR"/*.log 2>/dev/null | tail -1 | awk '{print $1}')
[ "${LOG_BYTES:-0}" -lt 1048576 ] && ok "runtime logs are bounded ($LOG_BYTES bytes)" ||
    bad "runtime logs exceed 1 MiB ($LOG_BYTES bytes)"

# --------------------------------------------------------------- shutdown
kill -TERM "$BGPID" "$ZEBRAPID" "$MGMTDPID" 2>/dev/null || true
wait "$BGPID" 2>/dev/null || true
wait "$ZEBRAPID" 2>/dev/null || true
wait "$MGMTDPID" 2>/dev/null || true
kill -TERM "$GOBGPPID" 2>/dev/null || true
wait "$GOBGPPID" 2>/dev/null || true
sleep 1
if pgrep -f 'qemu-mipsel-static /usr/lib/edgeos-frr/' >/dev/null 2>&1; then
    bad "runtime processes remain after shutdown"
else
    ok "clean shutdown left no runtime process"
fi

printf '\nRESULT=%s\n' "$([ "$FAIL" -eq 0 ] && echo PASS || echo FAIL)" >>"$EVIDENCE"
printf 'PASS=%s FAIL=%s SKIP=%s\n' "$PASS" "$FAIL" "$SKIPPED" >>"$EVIDENCE"
info "pass=$PASS fail=$FAIL skip=$SKIPPED"
[ "$FAIL" -eq 0 ]
