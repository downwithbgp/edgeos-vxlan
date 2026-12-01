#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# integration-runtime-hold.sh -- subprocess tests for the qualified
# edgeos-frr-runtime-hold lifetime and lock contract, exercised with the
# production reconciler and supervisor in an isolated container.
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

usage() {
    cat >&2 <<'EOF'
Usage: integration-runtime-hold.sh --runtime-deb FILE [options]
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
    { printf 'SKIP: set REQUIRE_NETNS_TEST=1 to run runtime-hold tests\n'; exit 0; }
if [ -z "$RUNTIME_DEB" ] || [ ! -f "$RUNTIME_DEB" ]; then usage; fi
for cmd in docker sha256sum tar mktemp; do
    command -v "$cmd" >/dev/null 2>&1 ||
        { printf 'BLOCKED: required command missing: %s\n' "$cmd"; exit 2; }
done
docker image inspect "$IMAGE" >/dev/null 2>&1 ||
    { printf 'BLOCKED: native reference image is missing: %s\n' "$IMAGE"; exit 2; }
actual_sha=$(sha256sum "$RUNTIME_DEB" | awk '{print $1}')
[ "$actual_sha" = "$EXPECT_SHA" ] ||
    { printf 'BLOCKED: runtime package SHA-256 mismatch\n'; exit 2; }
ok "qualified runtime artifact identity"

HOLD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/evpn-hold-test.XXXXXX")
dpkg-deb --fsys-tarfile "$RUNTIME_DEB" |
    tar -x -C "$HOLD_DIR" ./usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold ||
    { printf 'BLOCKED: cannot extract the runtime hold helper\n'; exit 2; }
HOLD=$HOLD_DIR/usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold
[ -x "$HOLD" ] || { printf 'BLOCKED: runtime hold helper is missing\n'; exit 2; }
[ -n "$EVIDENCE_DIR" ] && mkdir -p "$EVIDENCE_DIR"

SUBNET="2001:db8:9d:$(printf '%x' $(( $$ % 65535 )))::/64"
NET=evpn-hold-$$
NAMES=()
CLEANED=0
cleanup() {
    [ "$CLEANED" = 1 ] && return
    CLEANED=1
    local n
    for n in "${NAMES[@]:-}"; do
        if [ -n "$n" ]; then docker rm -f "$n" >/dev/null 2>&1 || true; fi
    done
    docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM HUP
docker network create --ipv6 --subnet "$SUBNET" "$NET" >/dev/null ||
    { printf 'BLOCKED: cannot create the IPv6 lab network\n'; exit 2; }

start_site() {
    local name=$1
    NAMES+=("$name")
    docker run -d --name "$name" --network "$NET" --privileged \
        --cap-add=NET_ADMIN --cap-add=SYS_ADMIN \
        -v "$ROOT:/workspace:ro" -v "$HOLD:/runtime-hold:ro" \
        -e SITE_NAME=F -e SITE_ROUTER_ID=10.0.0.1 \
        -e SITE_VTEP=2001:db8:10::1/64 -e SITE_PEER=2001:db8:10::2 \
        -e SITE_RD=65010:1 -e SITE_TENANT_ADDR=2001:db8:50::10/64 \
        -e EVPN_TEST_STOP_DEADLINE=3 \
        "$IMAGE" bash /workspace/packages/edgeos-evpn/test/lab-site.sh >/dev/null ||
        return 1
    local rc=
    for _ in $(seq 1 120); do
        rc=$(docker exec "$name" sh -c 'cat /tmp/lab/apply.rc 2>/dev/null' 2>/dev/null || true)
        [ -n "$rc" ] && break
        sleep 1
    done
    [ "$rc" = 0 ]
}

lock_held() {
    ! docker exec "$1" sh -c "flock -n -x '$2' true" >/dev/null 2>&1
}
lock_free() {
    docker exec "$1" sh -c "flock -n -x '$2' true" >/dev/null 2>&1
}
supervisor_alive() {
    # The bracket avoids matching this probe's own sh -c command line.
    docker exec "$1" sh -c \
        "pgrep -f '[e]vpn-instance-run' >/dev/null" \
        >/dev/null 2>&1
}
supervisor_gone() {
    ! docker exec "$1" sh -c \
        "pgrep -f '[e]vpn-instance-run' >/dev/null" \
        >/dev/null 2>&1
}
daemons_alive() {
    docker exec "$1" sh -c 'pgrep -x mgmtd >/dev/null && pgrep -x zebra >/dev/null && pgrep -x bgpd >/dev/null' \
        >/dev/null 2>&1
}
daemons_gone() {
    ! docker exec "$1" sh -c 'pgrep -x mgmtd >/dev/null || pgrep -x zebra >/dev/null || pgrep -x bgpd >/dev/null' \
        >/dev/null 2>&1
}
helper_pid() {
    docker exec "$1" sh -c 'cat /tmp/lab/instance.pid 2>/dev/null' 2>/dev/null || true
}
second_hold() {
    docker exec "$1" sh -c '
        /usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold \
          --instance evpn0 --runtime-prefix /usr/lib/edgeos-frr/current \
          --expect-version 10.7.1+edgeos3.0.1.e50-1 \
          --expect-profile er-x-edgeos3.0.1-4.14.54-UBNT-mipsel \
          -- /bin/true 2>&1
    ' 2>&1
}
stop_instance() {
    docker exec "$1" /tmp/lab/systemctl stop edgeos-evpn@evpn0.service >/dev/null 2>&1 || true
}

wait_for() {
    local name=$1 fn=$2
    for _ in $(seq 1 60); do
        "$fn" "$name" && return 0
        sleep 1
    done
    return 1
}
wait_lock_free() {
    local name=$1 lock=$2
    for _ in $(seq 1 60); do
        lock_free "$name" "$lock" && return 0
        sleep 1
    done
    return 1
}

# ---------------------------------------------------------------- case 1

A="evpn-hold-$$-a"
if start_site "$A"; then
    ok "runtime-hold fixture applied and supervisor started"
else
    blocked "runtime-hold fixture did not start"
fi
if daemons_alive "$A"; then ok "mgmtd/zebra/bgpd live under the hold helper"; else bad "daemons not live"; fi
if lock_held "$A" /run/edgeos-frr/.lifecycle.lock; then
    ok "global lifecycle lock is held while the instance runs"
else
    bad "global lifecycle lock is not held"
fi
if lock_held "$A" /run/edgeos-frr/.lifecycle.consumers/evpn0.lock; then
    ok "per-instance lock is held while the instance runs"
else
    bad "per-instance lock is not held"
fi

out=$(second_hold "$A")
rc=$?
if [ "$rc" != 0 ] && grep -Eq 'already active|instance lock' <<<"$out"; then
    ok "a second activation of evpn0 is refused by the per-instance lock"
else
    bad "second activation of evpn0 was not refused (rc=$rc)"
    printf '%s\n' "$out" >&2
fi

# An exclusive lock is what a package transaction needs; it must fail while
# the shared global lock is held by the helper and its child.
if ! lock_free "$A" /run/edgeos-frr/.lifecycle.lock; then
    ok "runtime replacement is blocked by the held global lock"
else
    bad "runtime replacement exclusive lock succeeded while the instance runs"
fi

pid=$(helper_pid "$A")
if [ -n "$pid" ]; then
    docker exec "$A" sh -c "kill -TERM '$pid'" >/dev/null 2>&1 || true
    if wait_for "$A" daemons_gone; then
        ok "SIGTERM to the hold helper stops the supervised daemons"
    else
        bad "SIGTERM did not stop the supervised daemons"
    fi
    if wait_for "$A" supervisor_gone; then
        ok "supervisor exited after SIGTERM of the hold helper"
    else
        bad "supervisor survived SIGTERM of the hold helper"
    fi
    if wait_lock_free "$A" /run/edgeos-frr/.lifecycle.lock &&
        wait_lock_free "$A" /run/edgeos-frr/.lifecycle.consumers/evpn0.lock; then
        ok "lifecycle and instance locks released after SIGTERM cleanup"
    else
        bad "locks remained after SIGTERM cleanup"
    fi
else
    blocked "hold helper PID is unavailable for SIGTERM test"
fi

# ---------------------------------------------------------------- case 2

B="evpn-hold-$$-b"
if start_site "$B"; then
    ok "second runtime-hold fixture applied and supervisor started"
else
    blocked "second runtime-hold fixture did not start"
fi
pid=$(helper_pid "$B")
if [ -n "$pid" ]; then
    docker exec "$B" sh -c "kill -KILL '$pid'" >/dev/null 2>&1 || true
    sleep 2
    if supervisor_alive "$B"; then
        ok "supervised child survives an unexpected SIGKILL of the hold helper"
    else
        note "supervised child did not survive the hold-helper SIGKILL"
    fi
    if daemons_alive "$B" && lock_held "$B" /run/edgeos-frr/.lifecycle.lock; then
        ok "global lock remains held while the surviving child/daemons live"
    else
        bad "global lock released while managed children may remain"
    fi
    if lock_held "$B" /run/edgeos-frr/.lifecycle.consumers/evpn0.lock; then
        ok "per-instance lock remains held while the surviving child lives"
    else
        bad "per-instance lock released while the surviving child lives"
    fi
    stop_instance "$B"
    if wait_for "$B" daemons_gone && wait_for "$B" supervisor_gone; then
        ok "stop remains possible after unexpected helper exit"
    else
        bad "stop did not clean up after unexpected helper exit"
    fi
    if wait_lock_free "$B" /run/edgeos-frr/.lifecycle.lock; then
        ok "global lock released after explicit stop cleanup"
    else
        bad "global lock remained after explicit stop cleanup"
    fi
else
    blocked "second hold helper PID is unavailable for SIGKILL test"
fi

if [ -n "$EVIDENCE_DIR" ]; then
    {
        printf 'runtime_hold_tests=pass:%s fail:%s blocked:%s\n' "$PASS" "$FAIL" "$BLOCKED"
        printf 'runtime_sha256=%s\n' "$actual_sha"
        printf 'global_lock=/run/edgeos-frr/.lifecycle.lock\n'
        printf 'instance_lock=/run/edgeos-frr/.lifecycle.consumers/evpn0.lock\n'
    } >"$EVIDENCE_DIR/runtime-hold.txt"
fi

printf 'runtime-hold: pass=%s fail=%s blocked=%s\n' "$PASS" "$FAIL" "$BLOCKED"
[ "$FAIL" -eq 0 ]
