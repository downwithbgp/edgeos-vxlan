#!/bin/bash
# Device-local Phase VIII-A HNAT state change for the maintenance window.
#
# --check    edit `system offload hwnat disable` in a scripted session and
#            show the pending subtree, then exit without commit. This proves
#            the exact node is accepted on the target firmware without
#            changing runtime state.
# --disable  set `system offload hwnat disable`, commit (no save), verify
#            runtime hw_nat=0. On any verification failure, invoke the
#            rollback to restore `enable` and return failure.
# --enable   delegate to hnat-rollback.sh --restore.
#
# The script never calls save, never reboots and never reloads a module.

set -u
umask 077

DIR=${HNAT_ROLLBACK_DIR:-/root.dev/hnat-rollback}
LOG=$DIR/state-change.log
RESULT=$DIR/result
CONFIG_BOOT=/config/config.boot
MODE=${1:---check}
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

write_session() {
    local name=$1
    local body=$2
    local file=$DIR/$name
    printf '%s\n' '#!/bin/vbash' 'source /opt/vyatta/etc/functions/script-template' 'configure' "$body" 'exit' >"$file"
    chmod 700 "$file"
    printf '%s\n' "$file"
}

verify_enabled() {
    [ "$(cat /proc/mt7621/hw_nat 2>/dev/null)" = "1" ] &&
        /usr/sbin/ubnt-adk show-offload 2>&1 | grep -q 'HWNAT offload module: loaded'
}

verify_disabled() {
    local hw off
    hw=$(cat /proc/mt7621/hw_nat 2>/dev/null || printf missing)
    off=$(/usr/sbin/ubnt-adk show-offload 2>&1 || true)
    {
        printf 'verify %s hw_nat=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$hw"
        printf '%s\n' "$off"
    } >>"$DIR/disable-runtime.txt"
    [ "$hw" = "0" ] || return 1
    if printf '%s\n' "$off" | grep -q 'HWNAT offload module: loaded'; then
        log "verify failed: show ubnt offload still reports loaded with hw_nat=0"
        return 1
    fi
    return 0
}

do_check() {
    local before after file out rc
    before=$(config_hash)
    log "check start before=$before mode=edit-no-commit"
    file=$(write_session check-disable-session.sh 'set system offload hwnat disable
show system offload')
    out=$DIR/check-disable-session.log
    run_timeout "$COMMIT_TIMEOUT" /bin/vbash "$file" >"$out" 2>&1
    rc=$?
    after=$(config_hash)
    if [ "$rc" -ne 0 ] || ! grep -q 'hwnat disable' "$out"; then
        log "check failed rc=$rc output=$(tr '\n' '|' <"$out")"
        printf 'STATE_CHECK_FAIL\n' >"$RESULT"
        return 1
    fi
    if [ "$before" != "$after" ] || ! verify_enabled; then
        log "check changed state before=$before after=$after hw_nat=$(cat /proc/mt7621/hw_nat 2>/dev/null)"
        printf 'STATE_CHECK_FAIL\n' >"$RESULT"
        return 1
    fi
    log "check ok: node accepted without commit; config.boot unchanged; hw_nat=1"
    printf 'STATE_CHECK_OK\n' >"$RESULT"
    return 0
}

do_disable() {
    local before after file out rc attempt
    before=$(config_hash)
    log "disable start before=$before mode=commit-only save=no"
    file=$(write_session disable-session.sh 'set system offload hwnat disable
commit')
    out=$DIR/disable-session.log
    : >"$out"
    rc=1
    attempt=1
    while [ "$attempt" -le "$ATTEMPTS" ]; do
        log "disable commit attempt $attempt/$ATTEMPTS"
        if [ "${HNAT_SET_STATE_TEST_FAIL:-0}" = "1" ]; then
            log "validation: forced disable commit failure"
            rc=1
        else
            run_timeout "$COMMIT_TIMEOUT" /bin/vbash "$file" >>"$out" 2>&1
            rc=$?
        fi
        if [ "$rc" -eq 0 ] && verify_disabled; then
            break
        fi
        log "disable attempt $attempt failed rc=$rc"
        attempt=$((attempt + 1))
        [ "$attempt" -le "$ATTEMPTS" ] && sleep "$RETRY_DELAY"
    done
    after=$(config_hash)
    if [ "$rc" -eq 0 ] && verify_disabled && [ "$before" = "$after" ]; then
        log "disable ok after=$after hw_nat=$(cat /proc/mt7621/hw_nat 2>/dev/null)"
        printf 'DISABLED\n' >"$RESULT"
        return 0
    fi
    log "disable did not produce the intended state; restoring enable"
    "$DIR/hnat-rollback.sh" --restore
    rc=$?
    log "automatic restore rc=$rc"
    if [ "$rc" -eq 0 ] && verify_enabled; then
        printf 'DISABLE_FAILED_RESTORED\n' >"$RESULT"
    else
        printf 'DISABLE_FAILED_RESTORE_FAILED\n' >"$RESULT"
    fi
    return 1
}

do_enable() {
    exec "$DIR/hnat-rollback.sh" --restore
}

case "$MODE" in
    --check) do_check ;;
    --disable) do_disable ;;
    --enable) do_enable ;;
    *)
        printf 'usage: %s --check|--disable|--enable\n' "$0" >&2
        exit 2
        ;;
esac
