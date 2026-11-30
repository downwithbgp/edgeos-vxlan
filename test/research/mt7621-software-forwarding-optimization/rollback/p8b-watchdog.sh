#!/bin/bash
# Device-local Phase VIII-B rollback watchdog.
#
# The controller touches `heartbeat` every few seconds while the experiment is
# armed. If the heartbeat becomes stale (controller SSH lost, host crashed or
# the experiment process died), or the absolute restoration deadline is
# reached, this watchdog invokes p8b-rollback.sh --restore. It does not depend
# on the controller connection after it has been started.
#
# The absolute deadline is passed by the controller as a Unix epoch. It must
# fall inside the maintainer-approved window. The watchdog has no lifetime
# beyond that deadline: reaching it is the trigger to restore.
#
# Environment:
#   P8B_DEADLINE            absolute restoration deadline (Unix epoch, required)
#   P8B_WATCHDOG_STALE      heartbeat age in seconds before rollback (default 60)
#   P8B_WATCHDOG_INTERVAL   polling interval in seconds (default 5)

set -u
umask 077

DIR=${P8B_ROLLBACK_DIR:-/root.dev/p8b-rollback}
LOG=$DIR/watchdog.log
PIDFILE=$DIR/watchdog.pid
HEARTBEAT=$DIR/heartbeat
ARMED=$DIR/armed
STALE=${P8B_WATCHDOG_STALE:-60}
DEADLINE=${P8B_DEADLINE:-0}
INTERVAL=${P8B_WATCHDOG_INTERVAL:-5}

mkdir -p "$DIR" 2>/dev/null || true
chmod 700 "$DIR" 2>/dev/null || true

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG"; }

case "$DEADLINE" in
    ''|*[!0-9]*)
        log "invalid or missing P8B_DEADLINE=$DEADLINE; refusing to run"
        exit 2
        ;;
esac
if [ "$DEADLINE" -le "$(date +%s)" ]; then
    log "P8B_DEADLINE=$DEADLINE is not in the future; refusing to run"
    exit 2
fi

printf '%s\n' "$$" >"$PIDFILE"
log "watchdog start pid=$$ stale=${STALE}s deadline=${DEADLINE} interval=${INTERVAL}s"

restore_and_exit() {
    local reason=$1
    log "$reason; invoking rollback"
    while [ -f "$ARMED" ]; do
        if "$DIR/p8b-rollback.sh" --restore; then
            rm -f "$ARMED"
            log "rollback ok"
            break
        fi
        log "rollback failed; retrying in ${INTERVAL}s"
        sleep "$INTERVAL"
    done
}

while [ -f "$ARMED" ]; do
    now=$(date +%s)
    if [ "$now" -ge "$DEADLINE" ]; then
        restore_and_exit "absolute deadline reached"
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

log "watchdog exit"
rm -f "$PIDFILE"
