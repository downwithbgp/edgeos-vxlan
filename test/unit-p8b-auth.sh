#!/bin/bash
# Off-device regression tests for the Phase VIII-B mutation authorization gate.
#
# No root, no network, no real /sys. The real device scripts are copied into a
# temporary rollback directory and pointed at a temporary fake root so the
# actual snapshot/apply/rollback/watchdog code is exercised. This is off-device
# validation, not physical target qualification.
#
# Usage: ./test/unit-p8b-auth.sh

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
RB=$ROOT/test/research/mt7621-software-forwarding-optimization/rollback
WORK=$(mktemp -d "${TMPDIR:-/tmp}/p8b-auth.XXXXXX") || exit 1
STATE=$WORK/state
FAKE=$WORK/root
PASS=0
FAIL=0

export P8B_ROLLBACK_DIR=$STATE
export P8B_ROOT=$FAKE
export P8B_TEST_MODE=1

cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

pass() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$*"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$*"; }
check_eq() {
    local got=$1 want=$2 label=$3
    if [ "$got" = "$want" ]; then pass "$label"; else fail "$label (got=$got want=$want)"; fi
}
check_ne() {
    local got=$1 want=$2 label=$3
    if [ "$got" != "$want" ]; then pass "$label"; else fail "$label (got=$got want!= $want)"; fi
}
now() { date +%s; }

mkdir -p "$STATE" "$FAKE/sys/class/net/itf0/queues/rx-0" \
    "$FAKE/sys/class/net/itf0/queues/tx-0" \
    "$FAKE/sys/class/net/switch0/queues/rx-0" \
    "$FAKE/sys/class/net/switch0/queues/tx-0" \
    "$FAKE/proc/sys/net/core" "$FAKE/proc/irq/18" \
    "$FAKE/proc/mt7621" "$FAKE/config" || exit 1

for iface in itf0 switch0; do
    printf 'e\n' >"$FAKE/sys/class/net/$iface/queues/rx-0/rps_cpus"
    printf '0\n' >"$FAKE/sys/class/net/$iface/queues/rx-0/rps_flow_cnt"
    printf '0\n' >"$FAKE/sys/class/net/$iface/queues/tx-0/xps_cpus"
done
printf '300\n' >"$FAKE/proc/sys/net/core/netdev_budget"
printf '2000\n' >"$FAKE/proc/sys/net/core/netdev_budget_usecs"
printf '1000\n' >"$FAKE/proc/sys/net/core/netdev_max_backlog"
printf '0\n' >"$FAKE/proc/sys/net/core/rps_sock_flow_entries"
printf '64\n' >"$FAKE/proc/sys/net/core/dev_weight"
printf 'f\n' >"$FAKE/proc/irq/18/smp_affinity"
printf '0-3\n' >"$FAKE/proc/irq/18/smp_affinity_list"
printf '1\n' >"$FAKE/proc/irq/18/effective_affinity"
printf '1\n' >"$FAKE/proc/mt7621/hw_nat"
printf 'test-config\n' >"$FAKE/config/config.boot"

cp "$RB"/p8b-*.sh "$STATE/" || exit 1
chmod 700 "$STATE"/*.sh
"$STATE/p8b-snapshot.sh" "$STATE/original-values.txt" >/dev/null || {
    printf 'FAIL  cannot create the test snapshot\n'
    exit 1
}
if [ -s "$STATE/original-values.txt" ]; then
    pass "test snapshot created"
else
    fail "test snapshot missing"
fi

set_baseline() {
    printf 'e\n' >"$FAKE/sys/class/net/itf0/queues/rx-0/rps_cpus"
    printf 'e\n' >"$FAKE/sys/class/net/switch0/queues/rx-0/rps_cpus"
    printf '300\n' >"$FAKE/proc/sys/net/core/netdev_budget"
    printf '1000\n' >"$FAKE/proc/sys/net/core/netdev_max_backlog"
    printf 'f\n' >"$FAKE/proc/irq/18/smp_affinity"
    printf '1\n' >"$FAKE/proc/irq/18/effective_affinity"
}
get_itf() { cat "$FAKE/sys/class/net/itf0/queues/rx-0/rps_cpus"; }

reset_state() {
    rm -f "$STATE/authorization" "$STATE/watchdog.state" "$STATE/heartbeat" \
        "$STATE/restored" "$STATE/armed" "$STATE/result" "$STATE/apply-result" \
        "$STATE/apply.log" "$STATE/rollback.log" "$STATE/watchdog.log" \
        "$STATE/watchdog-test.log"
    set_baseline
}

write_auth() {
    local gen=$1 restore=$2 deadline=$3 stale=$4 status=${5:-active}
    {
        printf 'generation=%s\n' "$gen"
        printf 'restore_at=%s\n' "$restore"
        printf 'deadline=%s\n' "$deadline"
        printf 'stale=%s\n' "$stale"
        printf 'status=%s\n' "$status"
    } >"$STATE/authorization"
}

write_state() {
    local gen=$1 pid=$2 restore=$3 deadline=$4 stale=$5
    {
        printf 'generation=%s\n' "$gen"
        printf 'pid=%s\n' "$pid"
        printf 'restore_at=%s\n' "$restore"
        printf 'deadline=%s\n' "$deadline"
        printf 'stale=%s\n' "$stale"
        printf 'started=%s\n' "$(now)"
    } >"$STATE/watchdog.state"
}

write_heartbeat() {
    {
        printf 'generation=%s\n' "$1"
        printf 'epoch=%s\n' "$(now)"
    } >"$STATE/heartbeat"
}

arm_fake() {
    local gen=$1 t restore deadline stale
    t=$(now)
    restore=$((t + 60))
    deadline=$((t + 120))
    stale=30
    write_auth "$gen" "$restore" "$deadline" "$stale"
    write_state "$gen" "$$" "$restore" "$deadline" "$stale"
    printf 'generation=%s\n' "$gen" >"$STATE/armed"
    write_heartbeat "$gen"
}

apply_spec() {
    local spec=$1 gen=$2
    P8B_GENERATION="$gen" "$STATE/p8b-apply.sh" "$spec" test \
        >"$STATE/apply-test.out" 2>&1
}

restore_with() {
    P8B_GENERATION="$1" "$STATE/p8b-rollback.sh" --restore >/dev/null 2>&1
}

status_with() {
    "$STATE/p8b-auth.sh" status "$1" >/dev/null 2>&1
}

spec=$(mktemp) || exit 1
printf 'rps\titf0\t0\n' >"$spec"

# 1. Mutation without an armed watchdog is rejected.
reset_state
apply_spec "$spec" gen-no-watchdog
check_ne "$?" "0" "mutation without authorization is rejected"
check_eq "$(get_itf)" "e" "rejected mutation left the value unchanged"

# 2. Mutation after stale-heartbeat expiration is rejected.
reset_state
arm_fake gen-stale
touch -d '2 minutes ago' "$STATE/heartbeat"
apply_spec "$spec" gen-stale
check_ne "$?" "0" "mutation after stale heartbeat is rejected"
check_eq "$(get_itf)" "e" "stale mutation left the value unchanged"

# 3. Mutation after the absolute deadline is rejected even with a fresh
#    heartbeat; restore_at is still in the future, so the deadline is the
#    deciding check.
reset_state
t=$(now)
write_auth gen-deadline $((t + 60)) $((t - 10)) 30
write_state gen-deadline "$$" $((t + 60)) $((t - 10)) 30
printf 'generation=%s\n' gen-deadline >"$STATE/armed"
write_heartbeat gen-deadline
apply_spec "$spec" gen-deadline
check_ne "$?" "0" "mutation after the absolute deadline is rejected"
check_eq "$(get_itf)" "e" "deadline mutation left the value unchanged"

# 3b. Dead watchdog PID is rejected.
reset_state
t=$(now)
write_auth gen-deadpid $((t + 60)) $((t + 120)) 30
write_state gen-deadpid 999999 $((t + 60)) $((t + 120)) 30
printf 'generation=%s\n' gen-deadpid >"$STATE/armed"
write_heartbeat gen-deadpid
apply_spec "$spec" gen-deadpid
check_ne "$?" "0" "dead watchdog PID is rejected"
check_eq "$(get_itf)" "e" "dead-PID mutation left the value unchanged"

# 3c. Heartbeat generation mismatch is rejected.
reset_state
arm_fake gen-hbmismatch
printf 'generation=%s\n' gen-other >"$STATE/heartbeat"
apply_spec "$spec" gen-hbmismatch
check_ne "$?" "0" "heartbeat generation mismatch is rejected"
check_eq "$(get_itf)" "e" "heartbeat-mismatch mutation left the value unchanged"

# 4. Mutation after rollback is rejected.
reset_state
arm_fake gen-restored
restore_with gen-restored
check_eq "$?" "0" "rollback after authorization succeeds"
check_eq "$(get_itf)" "e" "rollback restored the value"
apply_spec "$spec" gen-restored
check_ne "$?" "0" "mutation after rollback is rejected"
check_eq "$(get_itf)" "e" "post-rollback mutation left the value unchanged"

# 5. A stale experiment generation cannot authorize a new mutation.
reset_state
arm_fake gen-old
apply_spec "$spec" gen-new
check_ne "$?" "0" "stale generation is rejected"
check_eq "$(get_itf)" "e" "stale-generation mutation left the value unchanged"

# 6. Partial failure invokes restoration.
reset_state
arm_fake gen-partial
printf 'rps\titf0\t0\nsysctl\tnet.core.no_such_key\t1\n' >"$spec"
apply_spec "$spec" gen-partial
check_ne "$?" "0" "partial-failure mutation is rejected"
check_eq "$(get_itf)" "e" "partial failure restored the applied value"
status_with gen-partial
check_ne "$?" "0" "partial failure revoked the generation"

# 7. Valid authorization permits the expected mocked mutation.
reset_state
arm_fake gen-valid
printf 'rps\titf0\t0\n' >"$spec"
apply_spec "$spec" gen-valid
check_eq "$?" "0" "valid authorization permits the mutation"
check_eq "$(get_itf)" "0" "valid mutation wrote the expected value"
restore_with gen-valid >/dev/null 2>&1
check_eq "$(get_itf)" "e" "valid mutation was restored"

# 8. Restoration remains possible when mutation authorization has expired.
reset_state
t=$(now)
write_auth gen-expired $((t - 20)) $((t - 10)) 30
write_state gen-expired "$$" $((t - 20)) $((t - 10)) 30
touch "$STATE/armed"
write_heartbeat gen-expired
restore_with gen-expired
check_eq "$?" "0" "restoration works after authorization expiry"
check_eq "$(get_itf)" "e" "expired-authorization restore wrote the value"
apply_spec "$spec" gen-expired
check_ne "$?" "0" "expired authorization still rejects mutation"

# 9. Mutation and rollback are serialized by the shared lock.
reset_state
arm_fake gen-lock
printf 'rps\titf0\t0\n' >"$spec"
flock "$STATE/rollback.lock" -c 'sleep 2' &
LOCKPID=$!
sleep 0.2
apply_spec "$spec" gen-lock
check_ne "$?" "0" "mutation is rejected while the rollback lock is held"
check_eq "$(get_itf)" "e" "locked mutation left the value unchanged"
wait "$LOCKPID" 2>/dev/null || true
apply_spec "$spec" gen-lock
check_eq "$?" "0" "mutation succeeds after the lock is released"
check_eq "$(get_itf)" "0" "post-lock mutation wrote the value"
restore_with gen-lock >/dev/null 2>&1

# 10. Reproduce the setup-delay sequence: a live watchdog permits a mutation,
#     then the heartbeat goes stale, the watchdog restores and revokes, and the
#     same generation can no longer mutate.
reset_state
gen_setup="gen-setup-$$"
t=$(now)
restore_at=$((t + 60))
deadline=$((t + 120))
"$STATE/p8b-auth.sh" init "$gen_setup" "$restore_at" "$deadline" 5 >/dev/null || {
    fail "setup-delay: authorization init failed"
}
"$STATE/p8b-auth.sh" mark-armed "$gen_setup" >/dev/null || {
    fail "setup-delay: mark-armed failed"
}
P8B_GENERATION="$gen_setup" P8B_RESTORE_AT="$restore_at" P8B_DEADLINE="$deadline" \
    P8B_WATCHDOG_STALE=5 P8B_WATCHDOG_INTERVAL=1 \
    "$STATE/p8b-watchdog.sh" >>"$STATE/watchdog-test.log" 2>&1 &
WPID=$!
i=0
while [ "$i" -lt 20 ] && [ ! -f "$STATE/watchdog.state" ]; do
    sleep 0.2
    i=$((i + 1))
done
printf 'rps\titf0\t0\n' >"$spec"
apply_spec "$spec" "$gen_setup"
check_eq "$?" "0" "setup-delay: live watchdog permits the first mutation"
check_eq "$(get_itf)" "0" "setup-delay: first mutation wrote the value"
sleep 8
wait "$WPID" 2>/dev/null || true
check_eq "$(get_itf)" "e" "setup-delay: stale watchdog restored the value"
if grep -q 'heartbeat stale' "$STATE/watchdog.log" 2>/dev/null; then
    pass "setup-delay: watchdog log records the stale heartbeat"
else
    fail "setup-delay: watchdog log missing the stale heartbeat"
fi
apply_spec "$spec" "$gen_setup"
check_ne "$?" "0" "setup-delay: expired generation cannot mutate again"
check_eq "$(get_itf)" "e" "setup-delay: rejected mutation left the value unchanged"

rm -f "$spec"
printf '\nSummary: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
