#!/bin/bash
# shellcheck disable=SC2015
# Validate the device-local HNAT rollback before the maintenance window.
#
# Usage: ERX_HOST=ubnt@<router> ./validate-rollback.sh [evidence-dir]
#
# Checks:
#   1. install and --check (root, vbash, script-template, config session)
#   2. idempotent --restore commit; config.boot hash unchanged; hw_nat=1
#   3. a held configuration session does not block the commit and its pending
#      change is not applied by the rollback session
#   4. forced commit failure exercises the retry/failure path without touching
#      the configuration
#   5. the watchdog fires on a stale heartbeat and restores the enabled state
#   6. final hash, runtime state and no `save` in the installed scripts
#
# The device scripts live in /root.dev/hnat-rollback. Raw production state is
# not written to the evidence directory; only rollback logs and hashes.

set -u

ERX_HOST=${ERX_HOST:-}
HERE=$(cd "$(dirname "$0")" && pwd)
OUTDIR=${1:-"$HERE/../evidence/rollback"}
RDIR=/root.dev/hnat-rollback
REPORT=$OUTDIR/rollback-validation.txt
PASS=0
FAIL=0
INITIAL_HASH=

# shellcheck disable=SC1091
. "$HERE/rollback-ctl.sh"

mkdir -p "$OUTDIR"
: >"$REPORT"

record() { printf '%s\n' "$*" | tee -a "$REPORT"; }
ok() { PASS=$((PASS + 1)); record "PASS  $*"; }
bad() { FAIL=$((FAIL + 1)); record "FAIL  $*"; }

remote_hash() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n sha256sum /config/config.boot" 2>/dev/null | awk '{print $1}'
}
remote_hw() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        'sudo -n cat /proc/mt7621/hw_nat' 2>/dev/null
}
remote_result() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n cat $RDIR/result 2>/dev/null || true" 2>/dev/null
}
remote_watchdog_log() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n cat $RDIR/watchdog.log 2>/dev/null || true" 2>/dev/null
}
remote_showcfg_count() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /bin/cli-shell-api showCfg" 2>/dev/null | grep -c "$1" || true
}

record "Phase VIII-A device-local HNAT rollback validation"
record "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
record "Target: $ERX_HOST"
record "Rollback directory: $RDIR"
record "Commit policy: commit only, no save, no reboot, no module reload"
record ""

[ -n "$ERX_HOST" ] || { record "FAIL  ERX_HOST is required"; exit 1; }

INITIAL_HASH=$(remote_hash)
[ -n "$INITIAL_HASH" ] || { record "FAIL  cannot read /config/config.boot"; exit 1; }
record "Initial config.boot SHA-256: $INITIAL_HASH"
record ""

# 1. install and check
record "== 1. install and --check =="
if install_scripts >/dev/null 2>&1; then
    ok "installed device-local rollback scripts"
else
    bad "install failed"
fi
if remote_check >/dev/null 2>&1 && [ "$(remote_result)" = "CHECK_OK" ]; then
    ok "--check entered a configuration session and verified the offload state"
else
    bad "--check failed (result=$(remote_result))"
fi

# 2. idempotent restore
record ""
record "== 2. idempotent restore =="
BEFORE=$(remote_hash)
if remote_restore 30 3 2 >/dev/null 2>&1 && [ "$(remote_result)" = "OK" ]; then
    ok "restore commit returned OK"
else
    bad "restore commit failed (result=$(remote_result))"
fi
AFTER=$(remote_hash)
[ "$BEFORE" = "$AFTER" ] && ok "config.boot unchanged by the idempotent restore" \
    || bad "config.boot changed by the idempotent restore ($BEFORE -> $AFTER)"
[ "$(remote_hw)" = "1" ] && ok "runtime hw_nat=1 after restore" \
    || bad "runtime hw_nat is not 1 after restore"

# 3. held configuration session isolation
record ""
record "== 3. held configuration session =="
HOLD=$OUTDIR/hold-session.sh
cat >"$HOLD" <<'EOS'
#!/bin/vbash
source /opt/vyatta/etc/functions/script-template
configure
set system description "PHASE8-HOLD-SESSION-DO-NOT-APPLY"
sleep 15
exit
EOS
chmod 700 "$HOLD"
scp -q "$HOLD" "$ERX_HOST:/tmp/phase8-hold-session.sh" 2>/dev/null
ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
    'sudo -n chmod 700 /tmp/phase8-hold-session.sh' 2>/dev/null
ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
    'sudo -n /bin/vbash /tmp/phase8-hold-session.sh' >/dev/null 2>&1 &
HOLD_PID=$!
sleep 2
BEFORE=$(remote_hash)
if remote_restore 30 3 2 >/dev/null 2>&1 && [ "$(remote_result)" = "OK" ]; then
    ok "restore commit completed while another configuration session was held"
else
    bad "restore commit failed while another session was held"
fi
AFTER=$(remote_hash)
[ "$BEFORE" = "$AFTER" ] && ok "config.boot unchanged with a held session" \
    || bad "config.boot changed with a held session"
[ "$(remote_showcfg_count PHASE8-HOLD-SESSION-DO-NOT-APPLY)" = "0" ] \
    && ok "held session's pending change was not applied" \
    || bad "held session's pending change was applied by the rollback commit"
wait "$HOLD_PID" 2>/dev/null || true
ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
    'sudo -n rm -f /tmp/phase8-hold-session.sh' 2>/dev/null || true
rm -f "$HOLD"

# 4. forced failure path
record ""
record "== 4. forced commit failure =="
if remote_restore_fail 10 2 1 >/dev/null 2>&1; then
    bad "forced failure returned success"
else
    [ "$(remote_result)" = "FAIL" ] && ok "forced commit failure produced FAIL" \
        || bad "forced failure result was $(remote_result)"
fi
if remote_restore 30 3 2 >/dev/null 2>&1 && [ "$(remote_result)" = "OK" ]; then
    ok "normal restore reset the result to OK"
else
    bad "normal restore after forced failure did not return OK"
fi

# 5. watchdog stale-heartbeat trigger
record ""
record "== 5. watchdog stale-heartbeat trigger =="
ssh_run "rm -f $RDIR/result $RDIR/watchdog.log" >/dev/null 2>&1 || true
if arm 8 60 >/dev/null 2>&1; then
    ok "watchdog armed (stale=8s, max=60s)"
else
    bad "watchdog arm failed"
fi
WATCH_OK=0
i=0
while [ "$i" -lt 20 ]; do
    [ "$(remote_result)" = "OK" ] && { WATCH_OK=1; break; }
    sleep 2
    i=$((i + 1))
done
[ "$WATCH_OK" = "1" ] && ok "watchdog restored the enabled state after a stale heartbeat" \
    || bad "watchdog did not restore the enabled state within 40s"
remote_watchdog_log | grep -q 'heartbeat stale' \
    && ok "watchdog log records the stale heartbeat" \
    || bad "watchdog log does not record a stale heartbeat"
[ "$(remote_hw)" = "1" ] && ok "runtime hw_nat=1 after watchdog restore" \
    || bad "runtime hw_nat is not 1 after watchdog restore"
if disarm >/dev/null 2>&1; then
    ok "watchdog disarmed"
else
    bad "watchdog disarm failed"
fi

# 6. final state and no-save check
record ""
record "== 6. final state =="
FINAL_HASH=$(remote_hash)
[ "$FINAL_HASH" = "$INITIAL_HASH" ] && ok "config.boot SHA-256 unchanged end to end" \
    || bad "config.boot SHA-256 changed end to end ($INITIAL_HASH -> $FINAL_HASH)"
[ "$(remote_hw)" = "1" ] && ok "final runtime hw_nat=1" \
    || bad "final runtime hw_nat is not 1"
SAVE_LINES=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
    "sudo -n grep -nE '^[[:space:]]*save([[:space:]]|$)' $RDIR/hnat-rollback.sh $RDIR/hnat-watchdog.sh 2>/dev/null || true")
if [ -z "$SAVE_LINES" ]; then
    ok "no executable save call in the installed rollback scripts"
else
    bad "save call found in the rollback scripts: $SAVE_LINES"
fi
if remote_check >/dev/null 2>&1 && [ "$(remote_result)" = "CHECK_OK" ]; then
    ok "final --check passed"
else
    bad "final --check failed"
fi

record ""
record "Summary: $PASS passed, $FAIL failed"
record "Initial config.boot: $INITIAL_HASH"
record "Final config.boot:   $FINAL_HASH"

copy_logs "$OUTDIR" >/dev/null 2>&1 || true

[ "$FAIL" -eq 0 ]
