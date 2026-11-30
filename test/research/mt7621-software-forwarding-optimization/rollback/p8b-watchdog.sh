#!/bin/bash
# Device-local Phase VIII-B rollback watchdog.
#
# The controller touches `heartbeat` every few seconds while the experiment is
# armed. Restoration starts when the heartbeat becomes stale (controller SSH
# lost, host crashed or the experiment process died) or at the mutation hard
# stop (P8B_RESTORE_AT). The watchdog retries until the snapshot is restored.
# P8B_DEADLINE is the absolute verified-restoration deadline: it is checked
# while retrying and logged if it passes. The heartbeat cannot extend either
# P8B_RESTORE_AT or P8B_DEADLINE.
#
# The watchdog writes a generation-bound `watchdog.state` before it starts
# protecting the experiment. If the authorization is missing, stale, revoked or
# mismatched, it exits without pretending to provide independent protection.
#
# Environment:
#   P8B_GENERATION          experiment generation (required)
#   P8B_RESTORE_AT          mutation hard stop; restoration starts here (required)
#   P8B_DEADLINE            absolute restoration deadline (required; backstop)
#   P8B_WATCHDOG_STALE      heartbeat age in seconds before rollback (default 60)
#   P8B_WATCHDOG_INTERVAL   polling interval in seconds (default 5)

set -u
umask 077

DIR=${P8B_ROLLBACK_DIR:-/root.dev/p8b-rollback}
LOG=$DIR/watchdog.log
PIDFILE=$DIR/watchdog.pid
HEARTBEAT=$DIR/heartbeat
ARMED=$DIR/armed
GEN=${P8B_GENERATION:-}
STALE=${P8B_WATCHDOG_STALE:-60}
RESTORE_AT=${P8B_RESTORE_AT:-0}
DEADLINE=${P8B_DEADLINE:-0}
INTERVAL=${P8B_WATCHDOG_INTERVAL:-5}

mkdir -p "$DIR" 2>/dev/null || true
chmod 700 "$DIR" 2>/dev/null || true

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG"; }

[ -r "$DIR/p8b-auth.sh" ] || {
    log "missing $DIR/p8b-auth.sh; refusing to run"
    exit 2
}
# shellcheck disable=SC1091
# shellcheck source=p8b-auth.sh
. "$DIR/p8b-auth.sh"

case "$GEN" in
    ''|*[!A-Za-z0-9_.:-]*)
        log "invalid or missing P8B_GENERATION=$GEN; refusing to run"
        exit 2
        ;;
esac
case "$RESTORE_AT" in
    ''|*[!0-9]*)
        log "invalid or missing P8B_RESTORE_AT=$RESTORE_AT; refusing to run"
        exit 2
        ;;
esac
case "$DEADLINE" in
    ''|*[!0-9]*)
        log "invalid or missing P8B_DEADLINE=$DEADLINE; refusing to run"
        exit 2
        ;;
esac
if [ "$RESTORE_AT" -le "$(date +%s)" ]; then
    log "P8B_RESTORE_AT=$RESTORE_AT is not in the future; refusing to run"
    exit 2
fi
if [ "$DEADLINE" -le "$RESTORE_AT" ]; then
    log "P8B_DEADLINE=$DEADLINE must be later than P8B_RESTORE_AT=$RESTORE_AT; refusing to run"
    exit 2
fi
case "$STALE" in
    ''|*[!0-9]*)
        log "invalid P8B_WATCHDOG_STALE=$STALE; refusing to run"
        exit 2
        ;;
esac
case "$INTERVAL" in
    ''|*[!0-9]*)
        log "invalid P8B_WATCHDOG_INTERVAL=$INTERVAL; refusing to run"
        exit 2
        ;;
esac

printf '%s\n' "$$" >"$PIDFILE"
if ! p8b_auth_watchdog_start "$GEN" "$RESTORE_AT" "$DEADLINE" "$STALE"; then
    log "authorization invalid generation=$GEN; refusing to pretend to protect"
    rm -f "$PIDFILE"
    exit 2
fi
log "watchdog start pid=$$ generation=$GEN stale=${STALE}s restore_at=${RESTORE_AT} deadline=${DEADLINE} interval=${INTERVAL}s"

restore_and_exit() {
    local reason=$1 deadline_logged=0 now
    log "$reason; invoking rollback"
    while [ -f "$ARMED" ]; do
        if P8B_GENERATION="$GEN" "$DIR/p8b-rollback.sh" --restore; then
            rm -f "$ARMED"
            log "rollback ok"
            break
        fi
        now=$(date +%s)
        if [ "$now" -ge "$DEADLINE" ] && [ "$deadline_logged" -eq 0 ]; then
            log "absolute restoration deadline passed; continuing restore retries"
            deadline_logged=1
        fi
        log "rollback failed; retrying in ${INTERVAL}s"
        sleep "$INTERVAL"
    done
}

while [ -f "$ARMED" ]; do
    now=$(date +%s)
    if [ "$now" -ge "$RESTORE_AT" ]; then
        restore_and_exit "mutation hard stop reached"
        break
    fi
    # Clock-jump/defensive guard; with the arm invariant RESTORE_AT fires first.
    if [ "$now" -ge "$DEADLINE" ]; then
        restore_and_exit "absolute restoration deadline reached"
        break
    fi
    if [ -f "$HEARTBEAT" ]; then
        age=$((now - $(stat -c %Y "$HEARTBEAT")))
    else
        age=999999
    fi
    if [ "$age" -ge "$STALE" ]; then
        restore_and_exit "heartbeat stale age=${age}s"
        break
    fi
    sleep "$INTERVAL"
done

p8b_auth_watchdog_stop "$$"
log "watchdog exit"
rm -f "$PIDFILE"
