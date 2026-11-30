#!/bin/bash
# shellcheck disable=SC2015
# Validate the device-local Phase VIII-B rollback inside the approved window.
#
# Usage: ERX_HOST=ubnt@<router> ./validate-rollback.sh [evidence-dir]
#
# Checks:
#   1. install, read-only snapshot and --verify
#   2. guard watchdog
#   3. sysctl restore (net.core.netdev_max_backlog)
#   4. RPS restore on the research-path netdevs (itf0, switch0)
#   5. partial-failure handling
#   6. IRQ 18 affinity write/restore support (conditional; exactness recorded)
#   7. stale-heartbeat watchdog restore
#   8. mutation-hard-stop watchdog restore
#   9. final mutable/core state, config.boot hash and no-save/no-commit check
#
# The validator changes runtime values temporarily. Run it only inside the
# approved maintenance window with the maintainer's authorization. It writes
# only sysfs/procfs; the EdgeOS configuration is not touched.

set -u

ERX_HOST=${ERX_HOST:-}
HERE=$(cd "$(dirname "$0")" && pwd)
OUTDIR=${1:-"$HERE/../evidence/rollback"}
REPORT=$OUTDIR/rollback-validation.txt
PASS=0
FAIL=0
INITIAL_HASH=
GEN_SEQ=0
GEN=

# shellcheck disable=SC1091
# shellcheck source=p8b-ctl.sh
. "$HERE/p8b-ctl.sh"

mkdir -p "$OUTDIR"
: >"$REPORT"

record() { printf '%s\n' "$*" | tee -a "$REPORT"; }
ok() { PASS=$((PASS + 1)); record "PASS  $*"; }
bad() { FAIL=$((FAIL + 1)); record "FAIL  $*"; }
info() { record "INFO  $*"; }
new_gen() {
    GEN_SEQ=$((GEN_SEQ + 1))
    GEN="phase8b-validate-$GEN_SEQ-$$"
    export P8B_GENERATION="$GEN"
}
arm_guard() {
    new_gen
    arm "$GEN" "$GUARD_RESTORE" "$GUARD_DEADLINE" 90
}

remote_result() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR "$ERX_HOST" \
        "sudo -n cat $RDIR/result 2>/dev/null || true" 2>/dev/null
}
remote_hash() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR "$ERX_HOST" \
        "sudo -n sha256sum /config/config.boot" 2>/dev/null | awk '{print $1}'
}
remote_hw() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR "$ERX_HOST" \
        'sudo -n cat /proc/mt7621/hw_nat' 2>/dev/null
}
remote_watchdog_log() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR "$ERX_HOST" \
        "sudo -n cat $RDIR/watchdog.log 2>/dev/null || true" 2>/dev/null
}
get_value() {
    remote_get "$1" "$2" 2>/dev/null
}
apply_one() {
    local type=$1 key=$2 value=$3 label=$4 spec rc
    spec=$(mktemp) || return 1
    printf '%s\t%s\t%s\n' "$type" "$key" "$value" >"$spec"
    remote_apply "$spec" "$label"
    rc=$?
    rm -f "$spec"
    return "$rc"
}
wait_value() {
    local type=$1 key=$2 expected=$3 seconds=$4 i=0
    while [ "$i" -lt "$seconds" ]; do
        [ "$(get_value "$type" "$key")" = "$expected" ] && return 0
        sleep 2
        i=$((i + 2))
    done
    return 1
}
wait_result() {
    local expected=$1 seconds=$2 i=0
    while [ "$i" -lt "$seconds" ]; do
        [ "$(remote_result)" = "$expected" ] && return 0
        sleep 2
        i=$((i + 2))
    done
    return 1
}

record "Phase VIII-B device-local runtime rollback validation"
record "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
record "Target: <redacted>"
printf 'Target: %s\n' "$ERX_HOST" >&2
record "Rollback directory: $RDIR"
record "Policy: sysfs/procfs only; no configure, commit, save, reload or reboot"
record ""

[ -n "$ERX_HOST" ] || { record "FAIL  ERX_HOST is required"; exit 1; }

INITIAL_HASH=$(remote_hash)
[ -n "$INITIAL_HASH" ] || { record "FAIL  cannot read /config/config.boot"; exit 1; }
record "Initial config.boot SHA-256: $INITIAL_HASH"
record ""

record "== 1. install, snapshot and read-only verify =="
if install_scripts >/dev/null 2>&1; then
    ok "installed device-local rollback scripts"
else
    bad "install failed"
fi
if remote_snapshot >/dev/null 2>&1; then
    ok "wrote the original-value snapshot"
else
    bad "snapshot failed"
fi
if fetch_snapshot "$OUTDIR/original-values.txt" >/dev/null 2>&1 \
    && [ -s "$OUTDIR/original-values.txt" ]; then
    ok "fetched the sanitized snapshot ($(wc -l <"$OUTDIR/original-values.txt") lines)"
else
    bad "cannot fetch the snapshot"
fi
if remote_verify >/dev/null 2>&1 && [ "$(remote_result)" = "VERIFY_OK" ]; then
    ok "read-only verify reports every value at the snapshot"
else
    bad "read-only verify failed (result=$(remote_result))"
fi

# Guard the destructive checks below. If this shell dies, the watchdog
# restores the snapshot after the stale interval.
record ""
record "== 2. guard watchdog =="
disarm >/dev/null 2>&1 || true
GUARD_NOW=$(date +%s)
GUARD_RESTORE=$(( GUARD_NOW + 840 ))
GUARD_DEADLINE=$(( GUARD_NOW + 900 ))
new_gen
if arm "$GEN" "$GUARD_RESTORE" "$GUARD_DEADLINE" 90 >/dev/null 2>&1; then
    ok "guard watchdog armed (stale=90s, restore_at=$GUARD_RESTORE deadline=$GUARD_DEADLINE)"
else
    bad "guard watchdog arm failed"
    record "ABORT: guard watchdog not armed; destructive sections not run"
    copy_logs "$OUTDIR/device-logs" >/dev/null 2>&1 || true
    exit 1
fi
heartbeat >/dev/null 2>&1 || true

record ""
record "== 3. sysctl restore =="
ORIG_BACKLOG=$(get_value sysctl net.core.netdev_max_backlog)
info "original net.core.netdev_max_backlog=$ORIG_BACKLOG"
heartbeat >/dev/null 2>&1 || true
if apply_one sysctl net.core.netdev_max_backlog 1001 sysctl-test >/dev/null 2>&1 \
    && [ "$(get_value sysctl net.core.netdev_max_backlog)" = "1001" ]; then
    ok "temporary sysctl value applied and verified"
else
    bad "temporary sysctl value was not applied"
fi
heartbeat >/dev/null 2>&1 || true
if remote_restore >/dev/null 2>&1 && [ "$(remote_result)" = "OK" ]; then
    ok "snapshot restore returned OK"
else
    bad "snapshot restore did not return OK (result=$(remote_result))"
fi
[ "$(get_value sysctl net.core.netdev_max_backlog)" = "$ORIG_BACKLOG" ] \
    && ok "net.core.netdev_max_backlog restored to $ORIG_BACKLOG" \
    || bad "net.core.netdev_max_backlog not restored"
disarm >/dev/null 2>&1 || true
if ! arm_guard >/dev/null 2>&1; then
    bad "guard arm failed before the RPS test"
    exit 1
fi

record ""
record "== 4. RPS restore =="
ORIG_ITF_RPS=$(get_value rps itf0)
ORIG_SW_RPS=$(get_value rps switch0)
info "original itf0 rps_cpus=$ORIG_ITF_RPS switch0 rps_cpus=$ORIG_SW_RPS"
heartbeat >/dev/null 2>&1 || true
spec=$(mktemp)
printf 'rps\titf0\t0\nrps\tswitch0\t0\n' >"$spec"
if remote_apply "$spec" rps-test >/dev/null 2>&1; then
    ok "temporary RPS mask applied to itf0 and switch0"
else
    bad "temporary RPS mask apply failed"
fi
rm -f "$spec"
[ "$(get_value rps itf0)" = "0" ] && [ "$(get_value rps switch0)" = "0" ] \
    && ok "temporary RPS mask read back as 0" \
    || bad "temporary RPS mask did not read back"
heartbeat >/dev/null 2>&1 || true
if remote_restore >/dev/null 2>&1 && [ "$(remote_result)" = "OK" ]; then
    ok "RPS restore returned OK"
else
    bad "RPS restore did not return OK (result=$(remote_result))"
fi
[ "$(get_value rps itf0)" = "$ORIG_ITF_RPS" ] \
    && [ "$(get_value rps switch0)" = "$ORIG_SW_RPS" ] \
    && ok "itf0 and switch0 RPS masks restored exactly" \
    || bad "RPS masks not restored exactly"
disarm >/dev/null 2>&1 || true
if ! arm_guard >/dev/null 2>&1; then
    bad "guard arm failed before the partial-failure test"
    exit 1
fi

record ""
record "== 5. partial-failure handling =="
ORIG_BACKLOG=$(get_value sysctl net.core.netdev_max_backlog)
spec=$(mktemp)
printf 'sysctl\tnet.core.netdev_max_backlog\t1001\nsysctl\tnet.core.no_such_key\t1\n' >"$spec"
if remote_apply "$spec" partial-fail >/dev/null 2>&1; then
    bad "partial-failure apply returned success"
else
    ok "partial-failure apply rejected the invalid key and restored"
fi
rm -f "$spec"
[ "$(get_value sysctl net.core.netdev_max_backlog)" = "$ORIG_BACKLOG" ] \
    && ok "partial-failure restored the applied value" \
    || bad "partial-failure did not restore the applied value"
APPLY_LOG=$(ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR "$ERX_HOST" \
    "sudo -n cat $RDIR/apply.log 2>/dev/null || true" 2>/dev/null)
if printf '%s\n' "$APPLY_LOG" | grep -q 'apply rejected: type=sysctl key=net.core.no_such_key'; then
    ok "partial-failure apply.log records the rejected key"
else
    bad "partial-failure apply.log does not record the rejected key"
fi
disarm >/dev/null 2>&1 || true
if ! arm_guard >/dev/null 2>&1; then
    bad "guard arm failed before the IRQ test"
    exit 1
fi

record ""
record "== 6. Ethernet IRQ affinity support (conditional) =="
ORIG_IRQ=$(get_value irq_smp 18)
ORIG_EFF=$(get_value irq_effective 18)
info "original IRQ18 smp_affinity=$ORIG_IRQ effective=$ORIG_EFF"
heartbeat >/dev/null 2>&1 || true
IRQ_SUPPORTED=0
if apply_one irq_smp 18 2 irq-test >/dev/null 2>&1; then
    IRQ_SMP_AFTER=$(get_value irq_smp 18)
    IRQ_EFF_AFTER=$(get_value irq_effective 18)
    info "after write: smp_affinity=$IRQ_SMP_AFTER effective=$IRQ_EFF_AFTER"
    if [ "$IRQ_SMP_AFTER" = "2" ] && [ "$IRQ_EFF_AFTER" = "2" ]; then
        IRQ_SUPPORTED=1
        ok "IRQ18 migration to CPU1 is effective"
    elif [ "$IRQ_SMP_AFTER" = "2" ]; then
        info "IRQ18 smp_affinity accepted but effective affinity is $IRQ_EFF_AFTER; migration is not demonstrated"
    else
        info "IRQ18 smp_affinity did not read back as requested"
    fi
else
    irq_apply_rc=$?
    if [ "$irq_apply_rc" -eq 3 ]; then
        info "IRQ18 write not attempted: authorization invalid (apply rc=$irq_apply_rc)"
    else
        info "IRQ18 smp_affinity write rejected by the vendor kernel (apply rc=$irq_apply_rc)"
    fi
fi
heartbeat >/dev/null 2>&1 || true
remote_restore >/dev/null 2>&1 || true
IRQ_RESTORE_RESULT=$(remote_result)
RESTORED_IRQ=$(get_value irq_smp 18)
RESTORED_EFF=$(get_value irq_effective 18)
info "after restore: smp_affinity=$RESTORED_IRQ effective=$RESTORED_EFF result=$IRQ_RESTORE_RESULT"
[ "$RESTORED_IRQ" = "$ORIG_IRQ" ] \
    && ok "IRQ18 smp_affinity restored to $ORIG_IRQ" \
    || bad "IRQ18 smp_affinity not restored"
if [ "$RESTORED_EFF" = "$ORIG_EFF" ]; then
    ok "IRQ18 effective affinity restored to $ORIG_EFF"
else
    bad "IRQ18 effective affinity is $RESTORED_EFF, not the original $ORIG_EFF"
    IRQ_SUPPORTED=0
fi
record "IRQ18_MIGRATION_SUPPORTED=$IRQ_SUPPORTED"
disarm >/dev/null 2>&1 || true

record ""
record "== 7. stale-heartbeat watchdog =="
disarm >/dev/null 2>&1 || true
ssh_run "rm -f $RDIR/result" >/dev/null 2>&1 || true
STALE_NOW=$(date +%s)
STALE_RESTORE=$(( STALE_NOW + 120 ))
STALE_DEADLINE=$(( STALE_NOW + 180 ))
STALE_LOG_START=$(remote_watchdog_log | wc -l)
new_gen
if arm "$GEN" "$STALE_RESTORE" "$STALE_DEADLINE" 15 >/dev/null 2>&1; then
    ok "watchdog armed for the stale-heartbeat test (stale=15s)"
else
    bad "watchdog arm failed for the stale-heartbeat test"
fi
if apply_one sysctl net.core.netdev_max_backlog 1001 watchdog-stale >/dev/null 2>&1; then
    ok "temporary value applied before the stale-heartbeat test"
else
    bad "temporary value apply failed before the stale-heartbeat test"
fi
if wait_result OK 80 && [ "$(get_value sysctl net.core.netdev_max_backlog)" = "$ORIG_BACKLOG" ]; then
    ok "watchdog restored the snapshot after the heartbeat became stale"
else
    bad "watchdog did not restore within 80s (result=$(remote_result))"
fi
remote_watchdog_log | tail -n +$((STALE_LOG_START + 1)) | grep -q 'heartbeat stale' \
    && ok "watchdog log records the stale heartbeat" \
    || bad "watchdog log does not record a stale heartbeat"
disarm >/dev/null 2>&1 || true

record ""
record "== 8. mutation-hard-stop watchdog =="
ssh_run "rm -f $RDIR/result" >/dev/null 2>&1 || true
DEADLINE_NOW=$(date +%s)
DEADLINE_RESTORE=$(( DEADLINE_NOW + 60 ))
DEADLINE_DEADLINE=$(( DEADLINE_NOW + 90 ))
HARD_LOG_START=$(remote_watchdog_log | wc -l)
new_gen
if arm "$GEN" "$DEADLINE_RESTORE" "$DEADLINE_DEADLINE" 300 >/dev/null 2>&1; then
    ok "watchdog armed for the mutation-hard-stop test (restore_at=$DEADLINE_RESTORE deadline=$DEADLINE_DEADLINE)"
else
    bad "watchdog arm failed for the mutation-hard-stop test"
fi
if apply_one sysctl net.core.netdev_max_backlog 1001 watchdog-deadline >/dev/null 2>&1; then
    ok "temporary value applied before the mutation-hard-stop test"
else
    bad "temporary value apply failed before the mutation-hard-stop test"
fi
if wait_result OK 80 && [ "$(get_value sysctl net.core.netdev_max_backlog)" = "$ORIG_BACKLOG" ]; then
    ok "watchdog restored the snapshot at the mutation hard stop"
else
    bad "watchdog did not restore at the mutation hard stop (result=$(remote_result))"
fi
remote_watchdog_log | tail -n +$((HARD_LOG_START + 1)) | grep -q 'mutation hard stop' \
    && ok "watchdog log records the mutation hard stop" \
    || bad "watchdog log does not record the mutation hard stop"
disarm >/dev/null 2>&1 || true

record ""
record "== 9. final state =="
FINAL_HASH=$(remote_hash)
[ "$FINAL_HASH" = "$INITIAL_HASH" ] && ok "config.boot SHA-256 unchanged" \
    || bad "config.boot SHA-256 changed ($INITIAL_HASH -> $FINAL_HASH)"
[ "$(remote_hw)" = "1" ] && ok "runtime hw_nat=1" || bad "runtime hw_nat is not 1"
[ "$(get_value sysctl net.core.netdev_budget)" = "300" ] \
    && ok "netdev_budget is 300" || bad "netdev_budget is not 300"
[ "$(get_value sysctl net.core.netdev_budget_usecs)" = "2000" ] \
    && ok "netdev_budget_usecs is 2000" || bad "netdev_budget_usecs is not 2000"
[ "$(get_value sysctl net.core.netdev_max_backlog)" = "$ORIG_BACKLOG" ] \
    && ok "netdev_max_backlog is the original $ORIG_BACKLOG" \
    || bad "netdev_max_backlog is not the original"
[ "$(get_value rps itf0)" = "$ORIG_ITF_RPS" ] \
    && ok "itf0 RPS is the original $ORIG_ITF_RPS" || bad "itf0 RPS is not the original"
[ "$(get_value rps switch0)" = "$ORIG_SW_RPS" ] \
    && ok "switch0 RPS is the original $ORIG_SW_RPS" || bad "switch0 RPS is not the original"
SAVE_LINES=$(ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR "$ERX_HOST" \
    "sudo -n grep -nE '^[[:space:]]*(save|commit)([[:space:]]|$)' $RDIR/*.sh 2>/dev/null || true")
if [ -z "$SAVE_LINES" ]; then
    ok "no executable save/commit call in the installed scripts"
else
    bad "save/commit call found: $SAVE_LINES"
fi
if remote_restore >/dev/null 2>&1 && [ "$(remote_result)" = "OK" ]; then
    ok "final restore returned OK"
else
    info "final restore result: $(remote_result)"
fi

record ""
record "Summary: $PASS passed, $FAIL failed"
record "Initial config.boot: $INITIAL_HASH"
record "Final config.boot:   $FINAL_HASH"
record "IRQ18 migration supported: $IRQ_SUPPORTED"

copy_logs "$OUTDIR/device-logs" >/dev/null 2>&1 || true

[ "$FAIL" -eq 0 ]
