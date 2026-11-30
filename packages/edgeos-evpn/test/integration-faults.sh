#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# integration-faults.sh -- deterministic fault injection for the edgeos-evpn
# reconciler.  The production reconciler runs in an isolated container; the
# only adapter is an `ip` wrapper that fails or pauses selected commands.  The
# EdgeOS configuration API and service manager remain the existing fixtures.
#
# N6-R test double; not packaged-MIPS or hardware evidence.

set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH='' cd -- "$SELF/../../.." && pwd)
EXPECT_SHA=a88bc35189b5f34be7ce7028bcafa76e67297b0de0068b92fb2adafb8ab6d1de
RUNTIME_DEB=${EVPN_RUNTIME_DEB:-}
IMAGE=${EVPN_NATIVE_FRR_IMAGE:-edgeos-evpn-native-frr:10.7.1}
EVIDENCE_DIR=
PASS=0
FAIL=0
BLOCKED=0
CASES=()

usage() {
    cat >&2 <<'EOF'
Usage: integration-faults.sh --runtime-deb FILE [options]
Options: --runtime-deb FILE, --image REF, --evidence-dir DIR, -h
EOF
    exit 2
}
while [ $# -gt 0 ]; do
    case "$1" in
        --runtime-deb) RUNTIME_DEB=$2; shift 2 ;;
        --image) IMAGE=$2; shift 2 ;;
        --evidence-dir) EVIDENCE_DIR=$2; shift 2 ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done

ok() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; }
blocked() { BLOCKED=$((BLOCKED + 1)); printf 'BLOCKED: %s\n' "$1"; }
note() { printf 'NOTE: %s\n' "$1" >&2; }

[ "${REQUIRE_NETNS_TEST:-0}" = 1 ] ||
    { printf 'SKIP: set REQUIRE_NETNS_TEST=1 to run fault injection\n'; exit 0; }
if [ -z "$RUNTIME_DEB" ] || [ ! -f "$RUNTIME_DEB" ]; then usage; fi
for cmd in docker dpkg-deb sha256sum tar mktemp; do
    command -v "$cmd" >/dev/null 2>&1 ||
        { printf 'BLOCKED: required command missing: %s\n' "$cmd"; exit 2; }
done
docker image inspect "$IMAGE" >/dev/null 2>&1 ||
    { printf 'BLOCKED: native reference image is missing: %s\n' "$IMAGE"; exit 2; }
docker info >/dev/null 2>&1 ||
    { printf 'BLOCKED: Docker is not available\n'; exit 2; }
actual_sha=$(sha256sum "$RUNTIME_DEB" | awk '{print $1}')
[ "$actual_sha" = "$EXPECT_SHA" ] ||
    { printf 'BLOCKED: runtime package SHA-256 mismatch\n'; exit 2; }
ok "qualified runtime artifact identity"

HOLD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/evpn-fault-hold.XXXXXX")
dpkg-deb --fsys-tarfile "$RUNTIME_DEB" |
    tar -x -C "$HOLD_DIR" ./usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold ||
    { printf 'BLOCKED: cannot extract the runtime hold helper\n'; exit 2; }
HOLD=$HOLD_DIR/usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold
[ -x "$HOLD" ] || { printf 'BLOCKED: runtime hold helper is missing\n'; exit 2; }
[ -n "$EVIDENCE_DIR" ] && mkdir -p "$EVIDENCE_DIR"

SUBNET="2001:db8:9c:$(printf '%x' $(( $$ % 65535 )))::/64"
NET=evpn-faults-$$
CLEANED=0
cleanup() {
    [ "$CLEANED" = 1 ] && return
    CLEANED=1
    local n
    for n in "${CASES[@]:-}"; do
        if [ -n "$n" ]; then
            docker rm -f "$n" >/dev/null 2>&1 || true
        fi
    done
    docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM HUP
docker network create --ipv6 --subnet "$SUBNET" "$NET" >/dev/null ||
    { printf 'BLOCKED: cannot create the IPv6 lab network\n'; exit 2; }

start_case() {
    local name=$1
    CASES+=("$name")
    docker run -d --name "$name" --network "$NET" --privileged \
        --cap-add=NET_ADMIN --cap-add=SYS_ADMIN \
        -v "$ROOT:/workspace:ro" -v "$HOLD:/runtime-hold:ro" \
        -e SITE_NAME=F -e SITE_ROUTER_ID=10.0.0.1 \
        -e SITE_VTEP=2001:db8:10::1/64 -e SITE_PEER=2001:db8:10::2 \
        -e SITE_RD=65010:1 -e SITE_TENANT_ADDR=2001:db8:50::10/64 \
        -e LAB_APPLY=0 \
        "$IMAGE" bash /workspace/packages/edgeos-evpn/test/lab-site.sh >/dev/null ||
        return 1
    for _ in $(seq 1 90); do
        docker exec "$name" test -f /tmp/lab/ready >/dev/null 2>&1 && return 0
        sleep 1
    done
    return 1
}

apply_case() {
    local name=$1
    shift
    docker exec "$@" "$name" sh -c \
        'rm -f /tmp/lab/fault.rc; /tmp/lab/apply > /tmp/lab/fault.log 2>&1; echo $? > /tmp/lab/fault.rc' \
        >/dev/null 2>&1 || true
    docker exec "$name" sh -c 'cat /tmp/lab/fault.rc 2>/dev/null || echo missing' 2>/dev/null || echo missing
}

start_apply_bg() {
    local name=$1
    shift
    docker exec "$@" "$name" sh -c \
        'rm -f /tmp/lab/fault1.rc; /tmp/lab/apply > /tmp/lab/fault1.log 2>&1; echo $? > /tmp/lab/fault1.rc' \
        >/dev/null 2>&1 &
}

state_get() {
    docker exec "$1" sh -c "sed -n 's/^$2=//p' /tmp/lab/state/evpn0/state 2>/dev/null" 2>/dev/null || true
}
auth_get() {
    docker exec "$1" sh -c "sed -n 's/^$2=//p' /tmp/lab/state/evpn0/auth 2>/dev/null" 2>/dev/null || true
}
has_ns() { docker exec "$1" sh -c 'ip netns list 2>/dev/null | grep -q "^evpn0"' >/dev/null 2>&1; }
has_link() { docker exec "$1" sh -c "ip link show dev $2" >/dev/null 2>&1; }
has_bridge() { docker exec "$1" sh -c 'ip link show dev br5001' >/dev/null 2>&1; }
fault_log() { docker exec "$1" sh -c 'cat /tmp/lab/fault.log 2>/dev/null' 2>/dev/null || true; }
hold_log() { docker exec "$1" sh -c 'cat /tmp/lab/hold.log 2>/dev/null' 2>/dev/null || true; }
ready_get() { docker exec "$1" sh -c 'sed -n "s/^observed=//p" /tmp/lab/state/evpn0/ready 2>/dev/null' 2>/dev/null || true; }

# ---------------------------------------------------------------- cases

case_namespace_failure() {
    local name="evpn-fault-$$-ns" rc log
    start_case "$name" || { blocked "namespace failure: fixture start"; return; }
    rc=$(apply_case "$name" -e EVPN_FAULT='netns add evpn0')
    log=$(fault_log "$name")
    if [ "$rc" != 0 ] && grep -q 'injected fault' <<<"$log" &&
        ! has_ns "$name" && has_bridge "$name"; then
        ok "namespace creation failure detected; no namespace remains; tenant bridge preserved"
    else
        bad "namespace creation failure (rc=$rc ns=$(has_ns "$name" && echo yes || echo no) bridge=$(has_bridge "$name" && echo yes || echo no))"
        printf '%s\n' "$log" >&2
    fi
}

case_partial_veth() {
    local name="evpn-fault-$$-veth" rc log
    start_case "$name" || { blocked "partial veth: fixture start"; return; }
    rc=$(apply_case "$name" -e EVPN_FAULT='link set dev e0t5001 mtu')
    log=$(fault_log "$name")
    if [ "$rc" != 0 ] && grep -q 'injected fault' <<<"$log" &&
        ! has_ns "$name" && ! has_link "$name" e0t5001 && has_bridge "$name"; then
        ok "partial veth compensated; host veth and namespace removed; tenant bridge preserved"
    else
        bad "partial veth (rc=$rc host=$(has_link "$name" e0t5001 && echo yes || echo no) ns=$(has_ns "$name" && echo yes || echo no))"
        printf '%s\n' "$log" >&2
    fi
}

case_partial_vxlan() {
    local name="evpn-fault-$$-vxlan" rc log
    start_case "$name" || { blocked "partial VXLAN: fixture start"; return; }
    rc=$(apply_case "$name" -e EVPN_FAULT='link add name vxlan5001')
    log=$(fault_log "$name")
    if [ "$rc" != 0 ] && grep -q 'injected fault' <<<"$log" &&
        ! has_ns "$name" && ! has_link "$name" e0t5001 && has_bridge "$name"; then
        ok "partial VXLAN compensated; namespace and host veth removed; tenant bridge preserved"
    else
        bad "partial VXLAN (rc=$rc ns=$(has_ns "$name" && echo yes || echo no))"
        printf '%s\n' "$log" >&2
    fi
}

case_bridge_attach() {
    local name="evpn-fault-$$-attach" rc log
    start_case "$name" || { blocked "bridge attach: fixture start"; return; }
    rc=$(apply_case "$name" -e EVPN_FAULT='link set dev e0t5001 master')
    log=$(fault_log "$name")
    if [ "$rc" != 0 ] && grep -q 'injected fault' <<<"$log" &&
        ! has_ns "$name" && ! has_link "$name" e0t5001 && has_bridge "$name"; then
        ok "bridge attachment failure compensated; tenant bridge preserved"
    else
        bad "bridge attachment (rc=$rc host=$(has_link "$name" e0t5001 && echo yes || echo no))"
        printf '%s\n' "$log" >&2
    fi
}

case_failed_rollback() {
    local name="evpn-fault-$$-rollback" rc log observed phase failure auth lastgood
    start_case "$name" || { blocked "failed rollback: fixture start"; return; }
    rc=$(apply_case "$name" -e EVPN_FAULT='vxlan5001' -e EVPN_FAULT_CLEANUP='netns delete evpn0')
    log=$(fault_log "$name")
    observed=$(state_get "$name" observed)
    phase=$(state_get "$name" phase)
    failure=$(state_get "$name" failure)
    auth=$(auth_get "$name" status)
    lastgood=$(state_get "$name" last_good_generation)
    if [ "$rc" != 0 ] && [ "$observed" = failed ] && [ "$phase" = failed ] &&
        grep -q 'compensation failed' <<<"$failure" && [ "$auth" = revoked ] &&
        [ -z "$lastgood" ] && has_ns "$name"; then
        ok "failed rollback is reported failed (not restored); auth revoked; last-good not advanced"
    else
        bad "failed rollback (rc=$rc observed=$observed phase=$phase auth=$auth lastgood=${lastgood:-empty} failure=$failure)"
        printf '%s\n' "$log" >&2
    fi
}

case_watchdog_killed() {
    local name="evpn-fault-$$-watchdog" rc log auth
    start_case "$name" || { blocked "watchdog kill: fixture start"; return; }
    rc=$(apply_case "$name" -e EVPN_FAULT_KILL_WATCHDOG='link add name vb5001 type bridge')
    log=$(fault_log "$name")
    auth=$(auth_get "$name" status)
    if [ "$rc" != 0 ] && grep -q 'watchdog is not alive' <<<"$log" &&
        ! has_ns "$name" && ! has_link "$name" e0t5001 && [ "$auth" = revoked ]; then
        ok "VIII-B: killed watchdog rejects the next mutation; compensation removes owned state"
    else
        bad "watchdog kill (rc=$rc auth=$auth ns=$(has_ns "$name" && echo yes || echo no))"
        printf '%s\n' "$log" >&2
    fi
}

case_namespace_disappeared() {
    local name="evpn-fault-$$-disappear" rc
    start_case "$name" || { blocked "namespace disappearance: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "namespace disappearance baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    docker exec "$name" sh -c 'ip netns delete evpn0' >/dev/null 2>&1 || true
    rc=$(apply_case "$name")
    if [ "$rc" = 0 ] && has_ns "$name" && has_bridge "$name"; then
        ok "namespace disappearance detected and repaired by a second apply"
    else
        bad "namespace disappearance (rc=$rc ns=$(has_ns "$name" && echo yes || echo no))"
        fault_log "$name" >&2
    fi
}

case_runtime_corrupt() {
    local name="evpn-fault-$$-runtime" rc log
    start_case "$name" || { blocked "runtime corruption: fixture start"; return; }
    docker exec "$name" sh -c \
        'sed -i "s/^package-version=.*/package-version=bad/" /usr/lib/edgeos-frr/10.7.1/share/edgeos-frr-runtime.manifest' \
        >/dev/null 2>&1 || true
    rc=$(apply_case "$name")
    log=$(fault_log "$name")
    if [ "$rc" != 0 ] && grep -q 'runtime version' <<<"$log"; then
        ok "corrupted runtime version rejected before mutation"
    else
        bad "corrupted runtime (rc=$rc)"
        printf '%s\n' "$log" >&2
    fi
}

case_runtime_profile() {
    local name="evpn-fault-$$-profile" rc log
    start_case "$name" || { blocked "runtime profile: fixture start"; return; }
    docker exec "$name" sh -c \
        'sed -i "s/^target-profile=.*/target-profile=bad/" /usr/lib/edgeos-frr/10.7.1/share/edgeos-frr-runtime.manifest' \
        >/dev/null 2>&1 || true
    rc=$(apply_case "$name")
    log=$(fault_log "$name")
    if [ "$rc" != 0 ] && grep -q 'runtime profile' <<<"$log"; then
        ok "incompatible runtime profile rejected before mutation"
    else
        bad "incompatible runtime profile (rc=$rc)"
        printf '%s\n' "$log" >&2
    fi
}

case_package_marker() {
    local name="evpn-fault-$$-marker" rc log hold observed
    start_case "$name" || { blocked "package marker: fixture start"; return; }
    docker exec "$name" sh -c 'mkdir -p /run/edgeos-frr; : > /run/edgeos-frr/.lifecycle.package' \
        >/dev/null 2>&1 || true
    rc=$(apply_case "$name" -e EVPN_TEST_SERVICE_HEALTH_DEADLINE=3)
    log=$(fault_log "$name")
    hold=$(hold_log "$name")
    observed=$(state_get "$name" observed)
    if [ "$rc" != 0 ] &&
        grep -q 'package lifecycle operation is in progress' <<<"$hold" &&
        { [ "$observed" = failed ] || [ "$observed" = "" ]; }; then
        ok "active package transaction marker blocks supervisor startup; apply fails"
    else
        bad "package marker (rc=$rc observed=$observed)"
        printf '%s\n%s\n' "$log" "$hold" >&2
    fi
}

case_concurrent_apply() {
    local name="evpn-fault-$$-concurrent" rc log
    start_case "$name" || { blocked "concurrent apply: fixture start"; return; }
    start_apply_bg "$name" \
        -e EVPN_FAULT_SLEEP_PATTERN='link add name vb5001 type bridge' \
        -e EVPN_FAULT_SLEEP=30
    for _ in $(seq 1 30); do
        docker exec "$name" test -f /tmp/lab/fault.active >/dev/null 2>&1 && break
        sleep 1
    done
    rc=$(apply_case "$name")
    log=$(fault_log "$name")
    if [ "$rc" != 0 ] && grep -q 'instance lock' <<<"$log"; then
        ok "concurrent apply rejected by the instance lock"
    else
        bad "concurrent apply (rc=$rc)"
        printf '%s\n%s\n%s\n' '--- second apply ---' "$log" '--- first apply ---' >&2
        docker exec "$name" sh -c 'cat /tmp/lab/fault1.log 2>/dev/null' >&2 || true
    fi
}

case_disable_degraded() {
    local name="evpn-fault-$$-disable" rc observed desired
    start_case "$name" || { blocked "disable degraded: fixture start"; return; }
    rc=$(apply_case "$name")
    observed=$(state_get "$name" observed)
    if [ "$rc" != 0 ]; then
        bad "disable baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    docker exec "$name" sh -c \
        'printf "protocols evpn evpn0 disable|\n" >> /tmp/lab/db' >/dev/null 2>&1 ||
        true
    rc=$(apply_case "$name")
    desired=$(state_get "$name" desired)
    if [ "$rc" = 0 ] && [ "$desired" = disabled ] && ! has_ns "$name"; then
        ok "disablement while degraded stops the instance and removes owned resources"
    else
        bad "disable degraded (rc=$rc desired=$desired observed=$observed ns=$(has_ns "$name" && echo yes || echo no))"
        fault_log "$name" >&2
    fi
}

case_daemon_restart() {
    local name="evpn-fault-$$-daemon" rc old new observed
    start_case "$name" || { blocked "daemon restart: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "daemon restart baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    old=$(docker exec "$name" sh -c 'pgrep -x zebra | head -1' 2>/dev/null || true)
    docker exec "$name" sh -c 'pkill -x zebra' >/dev/null 2>&1 || true
    for _ in $(seq 1 30); do
        new=$(docker exec "$name" sh -c 'pgrep -x zebra | head -1' 2>/dev/null || true)
        [ -n "$new" ] && [ "$new" != "$old" ] && break
        sleep 1
    done
    observed=$(ready_get "$name")
    if [ -n "$new" ] && [ "$new" != "$old" ] && [ -n "$observed" ]; then
        ok "zebra termination restarted under supervision; readiness republished"
    else
        bad "daemon restart (old=$old new=$new observed=$observed)"
        fault_log "$name" >&2
        hold_log "$name" >&2
    fi
}

# ---------------------------------------------------------------- run

case_namespace_failure
case_partial_veth
case_partial_vxlan
case_bridge_attach
case_failed_rollback
case_watchdog_killed
case_namespace_disappeared
case_runtime_corrupt
case_runtime_profile
case_package_marker
case_concurrent_apply
case_disable_degraded
case_daemon_restart

printf 'fault injection: pass=%s fail=%s blocked=%s\n' "$PASS" "$FAIL" "$BLOCKED"
[ "$FAIL" -eq 0 ]
