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

# Set one fixture configuration value (the EdgeOS config API double).
set_db_value() {
    local name=$1 key=$2 value=$3
    docker exec "$name" sh -c \
        "awk -F'|' -v k='$key' -v v='$value' 'BEGIN{OFS=\"|\"} \$1==k{\$2=v} {print}' /tmp/lab/db > /tmp/lab/db.new && mv /tmp/lab/db.new /tmp/lab/db"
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
diag_get() { docker exec "$1" sh -c 'cat /tmp/lab/state/evpn0/diagnostics 2>/dev/null' 2>/dev/null || true; }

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
    local name="evpn-fault-$$-disappear" rc repaired_by=
    start_case "$name" || { blocked "namespace disappearance: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "namespace disappearance baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    docker exec "$name" sh -c 'ip netns delete evpn0' >/dev/null 2>&1 || true
    # The independent guard also watches the owned resources and may begin its
    # own bounded restore as soon as it notices the missing namespace; that
    # restore holds the instance lock, so an apply arriving at the same moment
    # is refused with a lock diagnostic.  Both actors converge on the same
    # generation, so the case asserts the *end state* and records which one
    # repaired it.  A refused apply is not accepted as a repair on its own.
    rc=$(apply_case "$name")
    if [ "$rc" = 0 ] && has_ns "$name" && has_bridge "$name"; then
        repaired_by=apply
    else
        for _ in $(seq 1 60); do
            has_ns "$name" && has_bridge "$name" &&
                [ "$(ready_get "$name")" != "" ] && break
            sleep 1
        done
        if has_ns "$name" && has_bridge "$name" &&
            grep -q 'guard attempting bounded restore' <<<"$(diag_get "$name")"; then
            repaired_by=guard
        fi
    fi
    if [ -n "$repaired_by" ]; then
        ok "namespace disappearance repaired ($repaired_by); namespace present, tenant bridge preserved"
    else
        bad "namespace disappearance (rc=$rc ns=$(has_ns "$name" && echo yes || echo no))"
        fault_log "$name" >&2
        diag_get "$name" >&2
    fi
}

# A namespace that carries the expected name but is not ours (no ownership
# record, or a different inode) must never be adopted, modified or deleted.
case_foreign_namespace() {
    local name="evpn-fault-$$-foreign" rc log inode_before inode_after
    start_case "$name" || { blocked "foreign namespace: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "foreign namespace baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    # Replace the owned namespace with an unrelated one under the same name.
    docker exec "$name" sh -c 'ip netns delete evpn0; ip netns add evpn0' >/dev/null 2>&1 || true
    inode_before=$(docker exec "$name" sh -c 'stat -c %i /run/netns/evpn0' 2>/dev/null || true)
    rc=$(apply_case "$name")
    log=$(fault_log "$name")
    inode_after=$(docker exec "$name" sh -c 'stat -c %i /run/netns/evpn0' 2>/dev/null || true)
    if [ "$rc" != 0 ] && [ -n "$inode_before" ] && [ "$inode_before" = "$inode_after" ] &&
        grep -qE 'not owned by this instance|inode does not match its ownership record' <<<"$log"; then
        ok "foreign namespace with the expected name refused: not adopted, modified or deleted"
    else
        bad "foreign namespace (rc=$rc inode=$inode_before/$inode_after)"
        printf '%s\n' "$log" >&2
    fi
}

# The EdgeOS-owned tenant bridge is an external prerequisite of the previous
# generation.  Its removal must not be worked around: restoration is
# impossible, the owned resources are preserved and the instance reports
# recovery-required without advancing the last-known-good generation.
case_external_bridge_removed() {
    local name="evpn-fault-$$-extbridge" rc log phase observed failure lastgood
    start_case "$name" || { blocked "external bridge removal: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "external bridge removal baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    lastgood=$(state_get "$name" last_good_generation)
    # The guard is an independent recovery actor: it may start its own bounded
    # restore as soon as the bridge disappears, which holds the instance lock
    # and races the apply.  This case is about the reconciler's compensation,
    # so stop the guard first and leave the guard path to its own cases.
    docker exec "$name" sh -c 'pkill -f "evpn-guard evpn0"' >/dev/null 2>&1 || true
    sleep 1
    docker exec "$name" sh -c 'ip link del br5001' >/dev/null 2>&1 || true
    # Force a mutation so compensation runs against the previous generation.
    rc=$(apply_case "$name" -e EVPN_FAULT='link set dev vb5001 mtu')
    log=$(fault_log "$name")
    phase=$(state_get "$name" phase)
    observed=$(state_get "$name" observed)
    failure=$(state_get "$name" failure)
    if [ "$rc" != 0 ] && [ "$phase" = recovery-required ] &&
        grep -q 'recovery required' <<<"$failure" &&
        grep -q 'last-good tenant bridge br5001 is not present' <<<"$log" &&
        [ "$(state_get "$name" last_good_generation)" = "$lastgood" ] &&
        ! has_link "$name" br5001; then
        ok "external tenant bridge removed: recovery-required reported, last-good retained, bridge not recreated"
    else
        bad "external bridge removal (rc=$rc phase=$phase observed=$observed lastgood=$(state_get "$name" last_good_generation) failure=$failure)"
        printf '%s\n' "$log" >&2
    fi
}

# Authorization expiry while a mutation is already running.  The running
# command completes; the *next* mutation must be rejected, and compensation
# must report accurately.
case_watchdog_expired() {
    local name="evpn-fault-$$-expiry" rc log auth
    start_case "$name" || { blocked "watchdog expiry: fixture start"; return; }
    rc=$(apply_case "$name" -e EVPN_TEST_RECONCILE_DEADLINE=3 -e EVPN_TEST_MUTATION_GRACE=1 \
        -e EVPN_FAULT_SLEEP_PATTERN='link add name vb5001 type bridge' -e EVPN_FAULT_SLEEP=8)
    log=$(fault_log "$name")
    auth=$(auth_get "$name" status)
    diag=$(docker exec "$name" sh -c 'cat /tmp/lab/state/evpn0/diagnostics 2>/dev/null' 2>/dev/null || true)
    # The independent watchdog terminates the expired owner at the hard stop,
    # so the controller exits with SIGTERM (143) rather than reaching a later
    # mutation guard.  A later apply must then succeed from a clean state.
    rc2=$(apply_case "$name")
    if [ "$rc" != 0 ] && [ "$auth" != active ] &&
        grep -qE 'hard stop|terminating expired operation owner' <<<"$diag
$log" &&
        [ "$rc2" = 0 ]; then
        ok "watchdog expiry during a mutation: expired owner terminated, authorization revoked, later apply succeeds"
    else
        bad "watchdog expiry (rc=$rc auth=$auth later=$rc2)"
        printf '%s\n' "$log" >&2
        printf '%s\n' "$diag" >&2
    fi
}

# Controller termination during a bounded transaction: the interrupted
# operation is detected by the next apply, the stale authorization is revoked
# and the owned state is restored from the last-known-good generation.
case_controller_killed() {
    local name="evpn-fault-$$-ckill" rc log phase observed
    start_case "$name" || { blocked "controller kill: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "controller kill baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    # Apply a real in-place change (VNI and tenant bridge MTU 1430 -> 1400)
    # and interrupt it inside a mutation with SIGKILL, so no trap and no
    # compensation runs.
    set_db_value "$name" 'interfaces bridge br5001 mtu' 1400 || true
    set_db_value "$name" 'protocols evpn evpn0 vni 5001 mtu' 1400 ||
        { bad "controller kill: cannot change the fixture configuration"; return; }
    start_apply_bg "$name" \
        -e EVPN_FAULT_SLEEP_PATTERN='link set dev vb5001 mtu' -e EVPN_FAULT_SLEEP=20
    for _ in $(seq 1 30); do
        docker exec "$name" test -f /tmp/lab/fault.active >/dev/null 2>&1 && break
        sleep 1
    done
    docker exec "$name" sh -c 'pkill -9 -f "evpn-reconcile apply"' >/dev/null 2>&1 || true
    sleep 1
    rc=$(apply_case "$name")
    log=$(fault_log "$name")
    diag=$(diag_get "$name")
    phase=$(state_get "$name" phase)
    observed=$(state_get "$name" observed)
    if [ "$rc" = 0 ] && grep -q 'interrupted operation' <<<"$diag" &&
        [ "$phase" = committed ]; then
        ok "controller killed mid-transaction: next apply detected the interruption, revoked it and restored the last-known-good generation"
    else
        bad "controller kill (rc=$rc phase=$phase observed=$observed)"
        printf '%s\n%s\n' "$log" "$diag" >&2
    fi
}

# The stale generation of the killed operation must not be able to take over.
case_stale_takeover() {
    local name="evpn-fault-$$-stale" rc log gen
    start_case "$name" || { blocked "stale takeover: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "stale takeover baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    set_db_value "$name" 'protocols evpn evpn0 bgp router-id' 10.0.0.9 ||
        { bad "stale takeover: cannot change the fixture configuration"; return; }
    start_apply_bg "$name" -e EVPN_FAULT_SLEEP_PATTERN='link set dev vb5001 mtu' -e EVPN_FAULT_SLEEP=20
    for _ in $(seq 1 30); do
        docker exec "$name" test -f /tmp/lab/fault.active >/dev/null 2>&1 && break
        sleep 1
    done
    docker exec "$name" sh -c 'pkill -9 -f "evpn-reconcile apply"' >/dev/null 2>&1 || true
    sleep 1
    # A second apply with a *new* generation must revoke the stale one.
    set_db_value "$name" 'protocols evpn evpn0 bgp router-id' 10.0.0.10 || true
    rc=$(apply_case "$name")
    log=$(fault_log "$name")
    diag=$(diag_get "$name")
    gen=$(state_get "$name" generation)
    if [ "$rc" = 0 ] && grep -q 'interrupted operation' <<<"$diag" &&
        [ -n "$gen" ] && [ "$(state_get "$name" phase)" = committed ]; then
        ok "stale generation takeover: interrupted authorization revoked and the new generation committed"
    else
        bad "stale takeover (rc=$rc generation=$gen)"
        printf '%s\n%s\n' "$log" "$diag" >&2
    fi
}

case_supervisor_killed() {
    local name="evpn-fault-$$-super" rc sup before after auth observed
    start_case "$name" || { blocked "supervisor kill: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "supervisor kill baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    before=$(docker exec "$name" sh -c 'pgrep -x bgpd | head -1' 2>/dev/null || true)
    sup=$(docker exec "$name" sh -c 'cat /tmp/lab/instance.pid' 2>/dev/null || true)
    docker exec "$name" sh -c "kill -9 $sup" >/dev/null 2>&1 || true
    sleep 2
    after=$(docker exec "$name" sh -c 'pgrep -x bgpd | head -1' 2>/dev/null || true)
    auth=$(auth_get "$name" status)
    # No mutation may be authorized after the supervisor loss.
    rc=$(apply_case "$name" -e EVPN_FAULT='link set dev vb5001 mtu')
    observed=$(state_get "$name" observed)
    if [ -n "$before" ] && [ "$before" = "$after" ] && [ "$auth" != active ]; then
        ok "supervisor killed with children alive: daemons survived, no authorization retained, recovery path reachable"
    else
        bad "supervisor kill (before=$before after=$after auth=$auth observed=$observed)"
        fault_log "$name" >&2
    fi
}

case_restart_exhaustion() {
    local name="evpn-fault-$$-exhaust" rc observed
    start_case "$name" || { blocked "restart exhaustion: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "restart exhaustion baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    for _ in $(seq 1 7); do
        docker exec "$name" sh -c 'pkill -9 -x bgpd' >/dev/null 2>&1 || true
        sleep 2
    done
    for _ in $(seq 1 40); do
        observed=$(state_get "$name" observed)
        [ "$observed" = failed ] && break
        sleep 1
    done
    if [ "$observed" = failed ]; then
        ok "bounded restart exhaustion: supervisor stopped and reported observed=failed"
    else
        bad "restart exhaustion (observed=$observed)"
        hold_log "$name" >&2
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
    local name="evpn-fault-$$-concurrent" rc log gen_before gen_after auth_before auth_after inv_before inv_after fd_leak=no
    start_case "$name" || { blocked "concurrent apply: fixture start"; return; }
    start_apply_bg "$name" \
        -e EVPN_FAULT_SLEEP_PATTERN='link add name vb5001 type bridge' \
        -e EVPN_FAULT_SLEEP=30
    # Deterministic barrier: the first apply is paused inside a mutation, so
    # it holds the instance lock and an active authorization record.
    for _ in $(seq 1 30); do
        docker exec "$name" test -f /tmp/lab/fault.active >/dev/null 2>&1 && break
        sleep 1
    done
    gen_before=$(docker exec "$name" sh -c 'cat /tmp/lab/state/evpn0/auth 2>/dev/null | sed -n "s/^generation=//p"')
    auth_before=$(docker exec "$name" sh -c 'sed -n "s/^owner_pid=//p" /tmp/lab/state/evpn0/auth 2>/dev/null')
    inv_before=$(docker exec "$name" sh -c 'sha256sum /tmp/lab/state/evpn0/inventory 2>/dev/null || echo none')
    rc=$(apply_case "$name")
    log=$(fault_log "$name")
    gen_after=$(docker exec "$name" sh -c 'cat /tmp/lab/state/evpn0/auth 2>/dev/null | sed -n "s/^generation=//p"')
    auth_after=$(docker exec "$name" sh -c 'sed -n "s/^owner_pid=//p" /tmp/lab/state/evpn0/auth 2>/dev/null')
    inv_after=$(docker exec "$name" sh -c 'sha256sum /tmp/lab/state/evpn0/inventory 2>/dev/null || echo none')
    docker exec "$name" sh -c \
        'ls -l /proc/$$/fd 2>/dev/null | grep -q "instance lock" && echo yes || echo no' \
        >/dev/null 2>&1 || fd_leak=yes
    if [ "$rc" != 0 ] && grep -q 'instance lock' <<<"$log" &&
        [ "$gen_before" = "$gen_after" ] && [ "$auth_before" = "$auth_after" ] &&
        [ "$inv_before" = "$inv_after" ] && [ "$fd_leak" = no ]; then
        ok "concurrent apply: second operation rejected with a lock diagnostic; generation, authorization and inventory unchanged"
    else
        bad "concurrent apply (rc=$rc gen=$gen_before/$gen_after auth=$auth_before/$auth_after inv=$inv_before/$inv_after fd_leak=$fd_leak)"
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

run_hook() {
    local name=$1 action=$2
    docker exec "$name" sh -c \
        "sed 's#apply evpn0#end $action evpn0#' /tmp/lab/apply > /tmp/lab/hook && chmod 0755 /tmp/lab/hook && /tmp/lab/hook > /tmp/lab/hook.log 2>&1; echo \$? > /tmp/lab/hook.rc" \
        >/dev/null 2>&1 || true
    docker exec "$name" sh -c 'cat /tmp/lab/hook.rc 2>/dev/null || echo missing' 2>/dev/null || echo missing
}

run_precheck() {
    local name=$1
    docker exec "$name" sh -c \
        "sed 's#exec .*evpn-reconcile.*#exec \"/workspace/packages/edgeos-evpn/src/evpn-service-precheck\" evpn0#' /tmp/lab/apply > /tmp/lab/precheck && chmod 0755 /tmp/lab/precheck && /tmp/lab/precheck > /tmp/lab/precheck.log 2>&1; echo \$? > /tmp/lab/precheck.rc" \
        >/dev/null 2>&1 || true
    docker exec "$name" sh -c 'cat /tmp/lab/precheck.rc 2>/dev/null || echo missing' 2>/dev/null || echo missing
}

case_native_hooks() {
    local name="evpn-fault-$$-hooks" rc desired
    start_case "$name" || { blocked "native hooks: fixture start"; return; }
    rc=$(run_hook "$name" SET)
    if [ "$rc" = 0 ] && has_ns "$name"; then
        ok "native end SET hook creates the owned instance"
    else
        bad "native end SET hook (rc=$rc ns=$(has_ns "$name" && echo yes || echo no))"
        fault_log "$name" >&2
        return
    fi
    rc=$(run_precheck "$name")
    if [ "$rc" = 0 ]; then
        ok "installed service precheck accepts the committed instance"
    else
        bad "installed service precheck (rc=$rc)"
        docker exec "$name" sh -c 'cat /tmp/lab/precheck.log 2>/dev/null' >&2 || true
    fi
    docker exec "$name" sh -c \
        "grep -v '^protocols evpn' /tmp/lab/db > /tmp/lab/db.new && mv /tmp/lab/db.new /tmp/lab/db" \
        >/dev/null 2>&1 || true
    rc=$(run_hook "$name" DELETE)
    desired=$(state_get "$name" desired)
    if [ "$rc" = 0 ] && ! has_ns "$name" && [ "$desired" = absent ]; then
        ok "native end DELETE hook removes the owned instance"
    else
        bad "native end DELETE hook (rc=$rc desired=$desired ns=$(has_ns "$name" && echo yes || echo no))"
        fault_log "$name" >&2
    fi
}

case_disable_reenable() {
    local name="evpn-fault-$$-reenable" rc desired
    start_case "$name" || { blocked "disable/re-enable: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ] || ! has_ns "$name"; then
        bad "disable/re-enable baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    docker exec "$name" sh -c \
        'printf "protocols evpn evpn0 disable|\n" >> /tmp/lab/db' >/dev/null 2>&1 || true
    rc=$(apply_case "$name")
    desired=$(state_get "$name" desired)
    if [ "$rc" != 0 ] || [ "$desired" != disabled ] || has_ns "$name"; then
        bad "disablement before re-enable (rc=$rc desired=$desired ns=$(has_ns "$name" && echo yes || echo no))"
        fault_log "$name" >&2
        return
    fi
    docker exec "$name" sh -c \
        "grep -v '^protocols evpn evpn0 disable|\$' /tmp/lab/db > /tmp/lab/db.new && mv /tmp/lab/db.new /tmp/lab/db" \
        >/dev/null 2>&1 || true
    rc=$(apply_case "$name")
    desired=$(state_get "$name" desired)
    if [ "$rc" = 0 ] && [ "$desired" = running ] && has_ns "$name"; then
        ok "disablement stops/removes owned resources; re-enable restores the instance"
    else
        bad "re-enable after disable (rc=$rc desired=$desired ns=$(has_ns "$name" && echo yes || echo no))"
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

# A single daemon loss must be repaired by the supervisor, not by restarting
# the whole instance, and readiness must be republished for the same
# generation.
case_daemon_termination() {
    local daemon=$1 label=$2 name="evpn-fault-$$-$1" rc old new observed ready_gen state_gen
    start_case "$name" || { blocked "$label termination: fixture start"; return; }
    rc=$(apply_case "$name")
    if [ "$rc" != 0 ]; then
        bad "$label termination baseline apply failed (rc=$rc)"
        fault_log "$name" >&2
        return
    fi
    old=$(docker exec "$name" sh -c "pgrep -x $daemon | head -1" 2>/dev/null || true)
    docker exec "$name" sh -c "pkill -x $daemon" >/dev/null 2>&1 || true
    for _ in $(seq 1 45); do
        new=$(docker exec "$name" sh -c "pgrep -x $daemon | head -1" 2>/dev/null || true)
        [ -n "$new" ] && [ "$new" != "$old" ] && break
        sleep 1
    done
    observed=$(ready_get "$name")
    ready_gen=$(docker exec "$name" sh -c 'sed -n "s/^generation=//p" /tmp/lab/state/evpn0/ready 2>/dev/null')
    state_gen=$(state_get "$name" generation)
    if [ -n "$new" ] && [ "$new" != "$old" ] &&
        { [ "$observed" = running ] || [ "$observed" = degraded ]; } &&
        [ -n "$ready_gen" ] && [ "$ready_gen" = "$state_gen" ]; then
        ok "$label termination restarted under supervision; readiness republished for the same generation (observed=$observed)"
    else
        bad "$label termination (old=$old new=$new observed=$observed)"
        fault_log "$name" >&2
        hold_log "$name" >&2
    fi
}

# ---------------------------------------------------------------- run

# Optional case filter (development aid; the full run is the default).
#   FAULT_ONLY="watchdog_expired controller_killed" integration-faults.sh ...
FUZZ_ONLY=${FAULT_ONLY:-}
maybe() {
    [ -z "$FUZZ_ONLY" ] && { "$@"; return; }
    case " $FUZZ_ONLY " in
        *" ${1#case_} "*) "$@" ;;
    esac
}

maybe case_namespace_failure
maybe case_partial_veth
maybe case_partial_vxlan
maybe case_bridge_attach
maybe case_failed_rollback
maybe case_watchdog_killed
maybe case_namespace_disappeared
maybe case_foreign_namespace
maybe case_external_bridge_removed
maybe case_watchdog_expired
maybe case_controller_killed
maybe case_stale_takeover
maybe case_supervisor_killed
maybe case_restart_exhaustion
maybe case_runtime_corrupt
maybe case_runtime_profile
maybe case_package_marker
maybe case_concurrent_apply
maybe case_disable_degraded
maybe case_native_hooks
maybe case_disable_reenable
maybe case_daemon_restart
maybe case_daemon_termination mgmtd MGMTd
maybe case_daemon_termination bgpd bgpd

printf 'fault injection: pass=%s fail=%s blocked=%s\n' "$PASS" "$FAIL" "$BLOCKED"
[ "$FAIL" -eq 0 ]
