#!/bin/bash
# Device-local Phase VIII-A HNAT restoration.
#
# Restores only the `system offload hwnat` node to `enable` and applies it
# with `commit`. It never calls `save`, never reboots, never reloads a module
# and never writes an undocumented hardware control.
#
# Modes:
#   --check    enter a scripted configuration session, show the offload
#              subtree and verify the current runtime state; no commit
#   --restore  set `system offload hwnat enable`, commit, verify runtime
#   --status   print the last result and runtime state
#
# Environment:
#   HNAT_COMMIT_TIMEOUT   seconds per commit attempt (default 30)
#   HNAT_COMMIT_ATTEMPTS  attempts (default 3)
#   HNAT_RETRY_DELAY      seconds between attempts (default 5)
#   HNAT_ROLLBACK_TEST_FAIL=1  force commit failure (validation only)
#
# The script is installed under /root.dev/hnat-rollback (mode 700). It is
# independent of the controller SSH connection; the watchdog invokes it when
# the controller heartbeat is stale.

set -u
umask 077

DIR=${HNAT_ROLLBACK_DIR:-/root.dev/hnat-rollback}
LOG=$DIR/rollback.log
RESULT=$DIR/result
LOCK=$DIR/rollback.lock
CONFIG_BOOT=/config/config.boot
MODE=${1:---restore}
COMMIT_TIMEOUT=${HNAT_COMMIT_TIMEOUT:-30}
ATTEMPTS=${HNAT_COMMIT_ATTEMPTS:-3}
RETRY_DELAY=${HNAT_RETRY_DELAY:-5}

mkdir -p "$DIR"
chmod 700 "$DIR" 2>/dev/null || true

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG"; }

config_hash() { sha256sum "$CONFIG_BOOT" 2>/dev/null | awk '{print $1}'; }

run_timeout() {
    local secs=$1
    shift
    ( exec 9>&-; "$@" ) &
    local pid=$!
    ( exec 9>&-; sleep "$secs"; kill -TERM "$pid" 2>/dev/null; sleep 2; kill -KILL "$pid" 2>/dev/null ) >/dev/null 2>&1 &
    local watcher=$!
    wait "$pid"
    local rc=$?
    kill "$watcher" 2>/dev/null
    wait "$watcher" 2>/dev/null
    return "$rc"
}

write_session_script() {
    local name=$1
    local body=$2
    local file=$DIR/$name
    printf '%s\n' '#!/bin/vbash' 'source /opt/vyatta/etc/functions/script-template' 'configure' "$body" 'exit' >"$file"
    chmod 700 "$file"
    printf '%s\n' "$file"
}

verify_enabled() {
    local hw off
    hw=$(cat /proc/mt7621/hw_nat 2>/dev/null || printf 'missing')
    off=$(/usr/sbin/ubnt-adk show-offload 2>&1 || true)
    if [ "$hw" = "1" ] && printf '%s\n' "$off" | grep -q 'HWNAT offload module: loaded'; then
        return 0
    fi
    log "runtime verification failed: hw_nat=$hw out=$(printf '%s' "$off" | tr '\n' '|')"
    return 1
}

do_check() {
    local file rc out
    log "check start"
    if [ "$(id -u)" -ne 0 ]; then
        log "check failed: not root"
        printf 'CHECK_FAIL\n' >"$RESULT"
        return 1
    fi
    if [ ! -x /bin/vbash ] || [ ! -f /opt/vyatta/etc/functions/script-template ]; then
        log "check failed: vbash or script-template missing"
        printf 'CHECK_FAIL\n' >"$RESULT"
        return 1
    fi
    file=$(write_session_script check-session.sh 'show system offload')
    out=$DIR/check-session.log
    run_timeout "$COMMIT_TIMEOUT" /bin/vbash "$file" >"$out" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ] || ! grep -q 'hwnat enable' "$out"; then
        log "check failed: rc=$rc output=$(tr '\n' '|' <"$out")"
        printf 'CHECK_FAIL\n' >"$RESULT"
        return 1
    fi
    if ! verify_enabled; then
        printf 'CHECK_FAIL\n' >"$RESULT"
        return 1
    fi
    log "check ok"
    printf 'CHECK_OK\n' >"$RESULT"
    return 0
}

do_restore() {
    local before after file out rc attempt
    exec 9>"$LOCK"
    if ! flock -n 9; then
        log "another rollback is running; exiting"
        return 0
    fi
    before=$(config_hash)
    log "restore start before=$before mode=commit-only save=no"
    file=$(write_session_script restore-session.sh 'set system offload hwnat enable
commit')
    out=$DIR/restore-session.log
    : >"$out"
    rc=1
    attempt=1
    while [ "$attempt" -le "$ATTEMPTS" ]; do
        log "commit attempt $attempt/$ATTEMPTS timeout=${COMMIT_TIMEOUT}s"
        if [ "${HNAT_ROLLBACK_TEST_FAIL:-0}" = "1" ]; then
            log "validation: forced commit failure"
            rc=1
        else
            run_timeout "$COMMIT_TIMEOUT" /bin/vbash "$file" >>"$out" 2>&1
            rc=$?
        fi
        if [ "$rc" -eq 0 ] && verify_enabled; then
            break
        fi
        log "attempt $attempt failed rc=$rc"
        attempt=$((attempt + 1))
        [ "$attempt" -le "$ATTEMPTS" ] && sleep "$RETRY_DELAY"
    done
    after=$(config_hash)
    if [ "$rc" -eq 0 ] && verify_enabled; then
        if [ "$before" != "$after" ]; then
            log "restore ok but config.boot changed before=$before after=$after"
            printf 'CONFIG_BOOT_CHANGED\n' >"$RESULT"
            return 2
        fi
        log "restore ok after=$after hw_nat=$(cat /proc/mt7621/hw_nat 2>/dev/null)"
        printf 'OK\n' >"$RESULT"
        return 0
    fi
    log "restore FAILED after=$after hw_nat=$(cat /proc/mt7621/hw_nat 2>/dev/null)"
    printf 'FAIL\n' >"$RESULT"
    return 1
}

do_status() {
    printf 'result=%s\n' "$(cat "$RESULT" 2>/dev/null || printf unknown)"
    printf 'hw_nat=%s\n' "$(cat /proc/mt7621/hw_nat 2>/dev/null || printf missing)"
    printf 'config_boot=%s\n' "$(config_hash)"
    printf 'watchdog_pid=%s\n' "$(cat "$DIR/watchdog.pid" 2>/dev/null || printf none)"
    printf 'armed=%s\n' "$([ -f "$DIR/armed" ] && printf yes || printf no)"
    if [ -f "$DIR/heartbeat" ]; then
        printf 'heartbeat_age_s=%s\n' "$(( $(date +%s) - $(stat -c %Y "$DIR/heartbeat") ))"
    else
        printf 'heartbeat_age_s=missing\n'
    fi
}

case "$MODE" in
    --check) do_check ;;
    --restore) do_restore ;;
    --status) do_status ;;
    *)
        printf 'usage: %s --check|--restore|--status\n' "$0" >&2
        exit 2
        ;;
esac
