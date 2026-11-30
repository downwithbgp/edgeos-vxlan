#!/bin/bash
# Controller-side installer and operator for the device-local HNAT rollback.
#
# Usage:
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh install
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh check
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh state-check
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh disable [timeout] [attempts] [delay]
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh enable [timeout] [attempts] [delay]
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh restore [timeout] [attempts] [delay]
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh arm [stale] [max]
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh heartbeat
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh disarm
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh status
#   ERX_HOST=ubnt@<router> ./rollback-ctl.sh copy-logs <dir>
#
# The device scripts live in /root.dev/hnat-rollback (mode 700). The rollback
# uses commit only; it never calls save. The watchdog is independent of this
# SSH connection once started.

set -u

ERX_HOST=${ERX_HOST:-}
HERE=$(cd "$(dirname "$0")" && pwd)
RDIR=/root.dev/hnat-rollback

die() { printf '%s\n' "$*" >&2; exit 1; }
need_host() { [ -n "$ERX_HOST" ] || die "ERX_HOST is required"; }

ssh_run() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" "sudo -n bash -c '$*'"
}

install_scripts() {
    need_host
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n mkdir -p $RDIR && sudo -n chmod 700 $RDIR" || die "cannot create $RDIR"
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n bash -c 'cat > $RDIR/hnat-rollback.sh && chmod 700 $RDIR/hnat-rollback.sh'" \
        <"$HERE/hnat-rollback.sh" || die "cannot install hnat-rollback.sh"
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n bash -c 'cat > $RDIR/hnat-watchdog.sh && chmod 700 $RDIR/hnat-watchdog.sh'" \
        <"$HERE/hnat-watchdog.sh" || die "cannot install hnat-watchdog.sh"
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n bash -c 'cat > $RDIR/hnat-set-state.sh && chmod 700 $RDIR/hnat-set-state.sh'" \
        <"$HERE/hnat-set-state.sh" || die "cannot install hnat-set-state.sh"
    printf '%s\n' "installed $RDIR ({hnat-rollback,hnat-watchdog,hnat-set-state}.sh, mode 700)"
}

remote_check() {
    need_host
    ssh_run "$RDIR/hnat-rollback.sh --check"
}

remote_restore() {
    need_host
    local timeout=${1:-30} attempts=${2:-3} delay=${3:-5}
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n env HNAT_COMMIT_TIMEOUT=$timeout HNAT_COMMIT_ATTEMPTS=$attempts HNAT_RETRY_DELAY=$delay $RDIR/hnat-rollback.sh --restore"
}

remote_state_check() {
    need_host
    ssh_run "$RDIR/hnat-set-state.sh --check"
}

remote_disable() {
    need_host
    local timeout=${1:-30} attempts=${2:-3} delay=${3:-5}
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n env HNAT_COMMIT_TIMEOUT=$timeout HNAT_COMMIT_ATTEMPTS=$attempts HNAT_RETRY_DELAY=$delay $RDIR/hnat-set-state.sh --disable"
}

remote_enable() {
    need_host
    local timeout=${1:-30} attempts=${2:-3} delay=${3:-5}
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n env HNAT_COMMIT_TIMEOUT=$timeout HNAT_COMMIT_ATTEMPTS=$attempts HNAT_RETRY_DELAY=$delay $RDIR/hnat-set-state.sh --enable"
}

remote_restore_fail() {
    need_host
    local timeout=${1:-10} attempts=${2:-2} delay=${3:-1}
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n env HNAT_ROLLBACK_TEST_FAIL=1 HNAT_COMMIT_TIMEOUT=$timeout HNAT_COMMIT_ATTEMPTS=$attempts HNAT_RETRY_DELAY=$delay $RDIR/hnat-rollback.sh --restore"
}

arm() {
    need_host
    local stale=${1:-45} max=${2:-2700}
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n bash -c 'touch $RDIR/heartbeat; touch $RDIR/armed; rm -f $RDIR/watchdog.pid; cd $RDIR; HNAT_WATCHDOG_STALE=$stale HNAT_WATCHDOG_MAX=$max setsid nohup ./hnat-watchdog.sh >> watchdog.log 2>&1 < /dev/null & echo armed'" || die "arm failed"
    sleep 1
}

heartbeat() {
    need_host
    ssh_run "touch $RDIR/heartbeat"
}

disarm() {
    need_host
    ssh_run "rm -f $RDIR/armed"
    local n=0
    while [ "$n" -lt 15 ]; do
        if ! ssh_run "test -f $RDIR/watchdog.pid"; then
            ssh_run "rm -f $RDIR/watchdog.pid"
            printf '%s\n' "disarmed"
            return 0
        fi
        sleep 1
        n=$((n + 1))
    done
    printf '%s\n' "disarm: watchdog pid file still present; inspect the device" >&2
    return 1
}

show_status() {
    need_host
    ssh_run "$RDIR/hnat-rollback.sh --status"
    ssh_run "ps w | grep -v grep | grep hnat-watchdog || true"
}

copy_logs() {
    need_host
    local out=${1:-./rollback-evidence}
    mkdir -p "$out"
    local f
    for f in rollback.log watchdog.log result restore-session.log check-session.log disable-runtime.txt state-change.log disable-session.log check-disable-session.log; do
        ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" "sudo -n cat $RDIR/$f" \
            >"$out/$f" 2>/dev/null || true
    done
    printf '%s\n' "copied logs to $out"
}

main() {
    local action=${1:-}
    shift || true
    case "$action" in
        install) install_scripts ;;
        check) remote_check ;;
        state-check) remote_state_check ;;
        disable) remote_disable "$@" ;;
        enable) remote_enable "$@" ;;
        restore) remote_restore "$@" ;;
        restore-fail) remote_restore_fail "$@" ;;
        arm) arm "$@" ;;
        heartbeat) heartbeat ;;
        disarm) disarm ;;
        status) show_status ;;
        copy-logs) copy_logs "$@" ;;
        *) die "usage: $0 install|check|state-check|disable|enable|restore|restore-fail|arm|heartbeat|disarm|status|copy-logs" ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
