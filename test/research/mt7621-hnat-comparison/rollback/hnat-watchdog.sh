#!/bin/bash
# Device-local Phase VIII-A HNAT rollback watchdog.
#
# The controller touches `heartbeat` every few seconds while the experiment is
# armed. If the heartbeat becomes stale (controller SSH lost, host crashed or
# the experiment process died), this watchdog invokes hnat-rollback.sh, which
# restores system offload hwnat enable with commit only. It does not depend on
# the controller connection after it has been started.
#
# Environment:
#   HNAT_WATCHDOG_STALE     heartbeat age in seconds before rollback (default 45)
#   HNAT_WATCHDOG_MAX       watchdog maximum lifetime in seconds (default 2700)
#   HNAT_WATCHDOG_INTERVAL  polling interval in seconds (default 5)

set -u
umask 077

DIR=${HNAT_ROLLBACK_DIR:-/root.dev/hnat-rollback}
LOG=$DIR/watchdog.log
PIDFILE=$DIR/watchdog.pid
HEARTBEAT=$DIR/heartbeat
ARMED=$DIR/armed
STALE=${HNAT_WATCHDOG_STALE:-45}
MAX=${HNAT_WATCHDOG_MAX:-2700}
INTERVAL=${HNAT_WATCHDOG_INTERVAL:-5}

mkdir -p "$DIR"
chmod 700 "$DIR" 2>/dev/null || true
printf '%s\n' "$$" >"$PIDFILE"
log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG"; }

log "watchdog start pid=$$ stale=${STALE}s max=${MAX}s interval=${INTERVAL}s"
start=$(date +%s)
while [ -f "$ARMED" ]; do
    now=$(date +%s)
    elapsed=$((now - start))
    if [ "$elapsed" -ge "$MAX" ]; then
        log "watchdog maximum lifetime reached (${elapsed}s); invoking rollback"
        "$DIR/hnat-rollback.sh" --restore
        log "rollback rc=$?"
        break
    fi
    if [ -f "$HEARTBEAT" ]; then
        age=$((now - $(stat -c %Y "$HEARTBEAT")))
    else
        age=999999
    fi
    if [ "$age" -ge "$STALE" ]; then
        log "heartbeat stale age=${age}s; invoking rollback"
        "$DIR/hnat-rollback.sh" --restore
        log "rollback rc=$?"
        break
    fi
    sleep "$INTERVAL"
done
log "watchdog exit"
rm -f "$PIDFILE"
