#!/bin/bash
# Controller-side installer and operator for the Phase VIII-B runtime rollback.
#
# Usage:
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh install
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh snapshot
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh fetch-snapshot <local-file>
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh verify
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh restore
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh status
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh get <type> <key>
#   P8B_GENERATION=<gen> ERX_HOST=... ./p8b-ctl.sh apply <spec-file> <label>
#   ERX_HOST=... ./p8b-ctl.sh arm <generation> <restore-at-epoch> <deadline-epoch> [stale]
#   ERX_HOST=... ./p8b-ctl.sh heartbeat <generation>
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh disarm
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh copy-logs <dir>
#   ERX_HOST=ubnt@<router> ./p8b-ctl.sh uninstall
#
# The device scripts live in /root.dev/p8b-rollback (mode 700). Mutations
# require a generation-bound authorization; `arm` writes it and starts the
# watchdog, and `apply` requires P8B_GENERATION in the controller environment.
# `disarm` restores first and refuses to remove the watchdog if restoration
# fails. The device scripts never call `commit` or `save`.

set -u

ERX_HOST=${ERX_HOST:-}
HERE=$(cd "$(dirname "$0")" && pwd)
RDIR=/root.dev/p8b-rollback
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR)

die() { printf '%s\n' "$*" >&2; exit 1; }
need_host() { [ -n "$ERX_HOST" ] || die "ERX_HOST is required"; }

safe_token() {
    case "$1" in
        ''|*[!A-Za-z0-9_.:-]*) die "unsafe token: $1" ;;
    esac
}

ssh_run() {
    need_host
    "${SSH[@]}" "$ERX_HOST" "sudo -n bash -c '$*'"
}

install_scripts() {
    need_host
    local f
    "${SSH[@]}" "$ERX_HOST" "sudo -n mkdir -p $RDIR && sudo -n chmod 700 $RDIR" \
        || die "cannot create $RDIR"
    for f in p8b-lib.sh p8b-auth.sh p8b-snapshot.sh p8b-rollback.sh \
             p8b-watchdog.sh p8b-apply.sh; do
        "${SSH[@]}" "$ERX_HOST" \
            "sudo -n bash -c 'cat > $RDIR/$f && chmod 700 $RDIR/$f'" <"$HERE/$f" \
            || die "cannot install $f"
    done
    printf '%s\n' "installed $RDIR (lib, auth, snapshot, rollback, watchdog, apply; mode 700)"
}

remote_snapshot() {
    need_host
    if ssh_run "test -f $RDIR/armed"; then
        die "snapshot refused: experiment is armed; restore and disarm first"
    fi
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR $RDIR/p8b-snapshot.sh"
}

fetch_snapshot() {
    need_host
    local out=${1:-./original-values.txt}
    "${SSH[@]}" "$ERX_HOST" "sudo -n cat $RDIR/original-values.txt" >"$out" \
        || die "cannot fetch snapshot"
    chmod 600 "$out" 2>/dev/null || true
    printf '%s\n' "wrote $out"
}

remote_env() {
    local gen=${P8B_GENERATION:-}
    local envs="P8B_ROLLBACK_DIR=$RDIR"
    if [ -n "$gen" ]; then
        envs="$envs P8B_GENERATION=$gen"
    fi
    printf '%s' "$envs"
}

remote_verify() {
    need_host
    local gen=${P8B_GENERATION:-}
    [ -z "$gen" ] || safe_token "$gen"
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env $(remote_env) $RDIR/p8b-rollback.sh --verify"
}

remote_restore() {
    need_host
    local gen=${P8B_GENERATION:-}
    [ -z "$gen" ] || safe_token "$gen"
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env $(remote_env) $RDIR/p8b-rollback.sh --restore"
}

remote_status() {
    need_host
    local gen=${P8B_GENERATION:-}
    [ -z "$gen" ] || safe_token "$gen"
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env $(remote_env) $RDIR/p8b-rollback.sh --status"
    ssh_run "ps w | grep -v grep | grep p8b-watchdog || true"
}

remote_get() {
    need_host
    local type=$1 key=$2
    safe_token "$type"
    safe_token "$key"
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR $RDIR/p8b-rollback.sh --get $type $key"
}

remote_apply() {
    need_host
    local spec=$1 label=$2 remote
    local gen=${P8B_GENERATION:-}
    [ -n "$gen" ] || die "P8B_GENERATION is required for a mutation"
    safe_token "$gen"
    safe_token "$label"
    [ -r "$spec" ] || die "spec file is not readable: $spec"
    remote=$("${SSH[@]}" "$ERX_HOST" 'sudo -n mktemp /tmp/p8b-spec.XXXXXX' 2>/dev/null)
    [ -n "$remote" ] || die "cannot allocate a remote spec file"
    "${SSH[@]}" "$ERX_HOST" "sudo -n bash -c 'cat > $remote && chmod 600 $remote'" <"$spec" \
        || die "cannot upload spec"
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR P8B_GENERATION=$gen $RDIR/p8b-apply.sh $remote $label"
    local rc=$?
    "${SSH[@]}" "$ERX_HOST" "sudo -n rm -f $remote" 2>/dev/null || true
    return "$rc"
}

arm() {
    need_host
    local gen=${1:-} restore_at=${2:-} deadline=${3:-} stale=${4:-60} now oldpid n
    safe_token "$gen"
    case "$restore_at" in ''|*[!0-9]*) die "restore-at epoch is required" ;; esac
    case "$deadline" in ''|*[!0-9]*) die "deadline epoch is required" ;; esac
    case "$stale" in ''|*[!0-9]*) die "stale must be numeric" ;; esac
    now=$(date +%s)
    [ "$restore_at" -gt "$now" ] || die "restore-at must be in the future"
    [ "$deadline" -gt "$restore_at" ] || die "deadline must be later than restore-at"
    [ "$stale" -gt 0 ] || die "stale must be positive"
    if ssh_run "test -f $RDIR/armed"; then
        die "already armed; restore and disarm before arming a second watchdog"
    fi
    if ! ssh_run "test -s $RDIR/original-values.txt"; then
        die "snapshot missing; run snapshot before arm"
    fi
    oldpid=$("${SSH[@]}" "$ERX_HOST" 'sudo -n bash -s' <<EOF
sed -n 's/^pid=//p' $RDIR/watchdog.state 2>/dev/null | tail -1
EOF
)
    case "$oldpid" in ''|*[!0-9]*) oldpid= ;; esac
    if [ -n "$oldpid" ]; then
        if "${SSH[@]}" "$ERX_HOST" "sudo -n kill -0 $oldpid" 2>/dev/null; then
            die "old watchdog pid $oldpid is still alive"
        fi
        ssh_run "rm -f $RDIR/watchdog.state"
    fi
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR $RDIR/p8b-auth.sh init $gen $restore_at $deadline $stale" \
        || die "authorization init failed"
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR $RDIR/p8b-auth.sh mark-armed $gen" \
        || die "armed marker failed"
    if ! "${SSH[@]}" "$ERX_HOST" \
        "sudo -n bash -c 'cd $RDIR; rm -f watchdog.pid; P8B_GENERATION=$gen P8B_RESTORE_AT=$restore_at P8B_DEADLINE=$deadline P8B_WATCHDOG_STALE=$stale setsid nohup ./p8b-watchdog.sh >> watchdog.log 2>&1 < /dev/null & echo armed'"; then
        ssh_run "rm -f $RDIR/armed"
        die "arm failed"
    fi
    n=0
    while [ "$n" -lt 5 ]; do
        ssh_run "test -f $RDIR/watchdog.state" && break
        sleep 1
        n=$((n + 1))
    done
    if ! ssh_run "test -f $RDIR/watchdog.state"; then
        ssh_run "rm -f $RDIR/armed"
        die "watchdog state missing after arm"
    fi
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR $RDIR/p8b-auth.sh heartbeat $gen" \
        || { ssh_run "rm -f $RDIR/armed"; die "heartbeat failed after arm"; }
    if ! "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR $RDIR/p8b-auth.sh status $gen"; then
        ssh_run "rm -f $RDIR/armed"
        die "authorization invalid after arm"
    fi
    printf 'armed generation=%s restore_at=%s deadline=%s stale=%ss\n' \
        "$gen" "$restore_at" "$deadline" "$stale"
}

heartbeat() {
    need_host
    local gen=${1:-${P8B_GENERATION:-}}
    [ -n "$gen" ] || die "generation is required"
    safe_token "$gen"
    "${SSH[@]}" "$ERX_HOST" \
        "sudo -n env P8B_ROLLBACK_DIR=$RDIR $RDIR/p8b-auth.sh heartbeat $gen"
}

disarm() {
    need_host
    if ! remote_restore; then
        die "restore failed; refusing to disarm the watchdog"
    fi
    ssh_run "rm -f $RDIR/armed"
    local n=0
    while [ "$n" -lt 20 ]; do
        if ! ssh_run "test -f $RDIR/watchdog.pid"; then
            ssh_run "rm -f $RDIR/watchdog.pid"
            printf '%s\n' "disarmed; authorization revoked and snapshot restored"
            return 0
        fi
        sleep 1
        n=$((n + 1))
    done
    printf '%s\n' "disarm: watchdog pid file still present; inspect the device" >&2
    return 1
}

copy_logs() {
    need_host
    local out=${1:-./p8b-evidence}
    mkdir -p "$out"
    local f
    for f in rollback.log watchdog.log apply.log result apply-result verify-all.log \
             verify-mutable.log original-values.txt authorization watchdog.state \
             restored; do
        "${SSH[@]}" "$ERX_HOST" "sudo -n cat $RDIR/$f" >"$out/$f" 2>/dev/null || true
    done
    printf '%s\n' "copied logs to $out"
}

uninstall() {
    need_host
    if ssh_run "test -f $RDIR/armed"; then
        die "refusing to uninstall while armed; restore and disarm first"
    fi
    ssh_run "rm -rf $RDIR"
    printf '%s\n' "removed $RDIR"
}

main() {
    local action=${1:-}
    shift || true
    case "$action" in
        install) install_scripts ;;
        snapshot) remote_snapshot ;;
        fetch-snapshot) fetch_snapshot "$@" ;;
        verify) remote_verify ;;
        restore) remote_restore ;;
        status) remote_status ;;
        get) remote_get "$@" ;;
        apply) remote_apply "$@" ;;
        arm) arm "$@" ;;
        heartbeat) heartbeat "$@" ;;
        disarm) disarm ;;
        copy-logs) copy_logs "$@" ;;
        uninstall) uninstall ;;
        *) die "usage: $0 install|snapshot|fetch-snapshot|verify|restore|status|get|apply|arm|heartbeat|disarm|copy-logs|uninstall" ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
