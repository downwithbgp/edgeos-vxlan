#
# edgeos-frr-runtime active-consumer lifecycle guard.
#
# The package and every consumer share a global lock and a transaction marker
# under /run/edgeos-frr.  A consumer holds the global lock shared for the
# lifetime of its instance and a per-instance exclusive lock for duplicate
# protection.  A package operation takes the global lock exclusive and leaves
# a marker present for the whole unpack/configure/remove window.  Consumer
# activation refuses to start while the marker exists, and package operations
# refuse while any consumer lock or live consumer record exists.
#
# EDGEOS_FRR_RUN_DIR is a test hook only; production uses /run/edgeos-frr.

frr_lifecycle_rundir()
{
    printf '%s\n' "${EDGEOS_FRR_RUN_DIR:-/run/edgeos-frr}"
}

frr_lifecycle_fail()
{
    printf 'edgeos-frr-runtime: %s\n' "$*" >&2
    exit 1
}

frr_lifecycle_ensure_rundir()
{
    rundir=$(frr_lifecycle_rundir)
    [ -d "$rundir" ] || mkdir -p "$rundir" ||
        frr_lifecycle_fail "cannot create $rundir"
    chmod 0700 "$rundir" 2>/dev/null || true
}

frr_lifecycle_boot_id()
{
    cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf 'unknown\n'
}

# Print "boot-id:starttime" for a process.  The starttime is field 22 of
# /proc/<pid>/stat; the comm field is stripped first so a comm containing
# spaces does not shift the fields.
frr_lifecycle_proc_identity()
{
    pid=$1
    case "$pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ -r "/proc/$pid/stat" ] || return 1
    stat=$(cat "/proc/$pid/stat" 2>/dev/null) || return 1
    rest=${stat##*) }
    set -- $rest
    [ $# -ge 20 ] || return 1
    printf '%s:%s\n' "$(frr_lifecycle_boot_id)" "${20}"
}

# Compare a recorded process identity with the live process table.
frr_lifecycle_process_matches()
{
    pid=$1
    boot=$2
    start=$3
    case "$pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    if [ -n "$boot" ] && [ -n "$start" ]; then
        current=$(frr_lifecycle_proc_identity "$pid") || {
            kill -0 "$pid" 2>/dev/null
            return $?
        }
        [ "$current" = "$boot:$start" ]
        return $?
    fi
    kill -0 "$pid" 2>/dev/null
}

frr_lifecycle_marker_value()
{
    marker=$1
    key=$2
    awk -F= -v k="$key" '$1 == k { print $2; exit }' "$marker" 2>/dev/null || true
}

frr_lifecycle_marker_owner_alive()
{
    marker=$1
    pid=$(frr_lifecycle_marker_value "$marker" pid)
    boot=$(frr_lifecycle_marker_value "$marker" boot-id)
    start=$(frr_lifecycle_marker_value "$marker" starttime)
    [ -n "$pid" ] || return 1
    frr_lifecycle_process_matches "$pid" "$boot" "$start"
}

frr_lifecycle_record_process_alive()
{
    record=$1
    for key in pid child-pid; do
        pid=$(frr_lifecycle_marker_value "$record" "$key")
        [ -n "$pid" ] || continue
        boot=$(frr_lifecycle_marker_value "$record" "$key-boot-id")
        start=$(frr_lifecycle_marker_value "$record" "$key-starttime")
        if frr_lifecycle_process_matches "$pid" "$boot" "$start"; then
            return 0
        fi
    done
    return 1
}

frr_lifecycle_consumers_dir()
{
    printf '%s/.lifecycle.consumers\n' "$(frr_lifecycle_rundir)"
}

# A held per-instance lock means a consumer is still active even if the
# global lock was lost (for example after an unexpected supervisor exit).
frr_lifecycle_instance_locks_active()
{
    consumers=$(frr_lifecycle_consumers_dir)
    [ -d "$consumers" ] || return 1
    for lock in "$consumers"/*.lock; do
        [ -e "$lock" ] || continue
        exec 8>>"$lock" || continue
        if ! flock -n -x 8; then
            exec 8>&-
            return 0
        fi
        exec 8>&-
    done
    return 1
}

frr_lifecycle_records_active()
{
    consumers=$(frr_lifecycle_consumers_dir)
    [ -d "$consumers" ] || return 1
    for record in "$consumers"/*.active/record; do
        [ -e "$record" ] || continue
        frr_lifecycle_record_process_alive "$record" && return 0
    done
    return 1
}

frr_lifecycle_cleanup_stale_records()
{
    consumers=$(frr_lifecycle_consumers_dir)
    [ -d "$consumers" ] || return 0
    for active in "$consumers"/*.active; do
        [ -d "$active" ] || continue
        rm -rf "$active"
    done
}

frr_lifecycle_begin()
{
    operation=${1:-unknown}
    version=${2:-}
    frr_lifecycle_ensure_rundir
    rundir=$(frr_lifecycle_rundir)
    lock="$rundir/.lifecycle.lock"
    marker="$rundir/.lifecycle.package"
    tmp="$rundir/.lifecycle.package.$$"

    command -v flock >/dev/null 2>&1 ||
        frr_lifecycle_fail "flock is required to guard package lifecycle operations"

    exec 9>>"$lock" || frr_lifecycle_fail "cannot open $lock"
    if ! flock -n -x 9; then
        exec 9>&-
        frr_lifecycle_fail "an active consumer holds $lock; refusing $operation"
    fi
    if frr_lifecycle_instance_locks_active; then
        exec 9>&-
        frr_lifecycle_fail "an instance lock is held; refusing $operation"
    fi
    if frr_lifecycle_records_active; then
        exec 9>&-
        frr_lifecycle_fail "a live consumer record exists; refusing $operation"
    fi
    frr_lifecycle_cleanup_stale_records
    if [ -e "$marker" ] && frr_lifecycle_marker_owner_alive "$marker"; then
        exec 9>&-
        frr_lifecycle_fail "another package lifecycle operation is active; refusing $operation"
    fi

    umask 022
    pid=$$
    boot=$(frr_lifecycle_boot_id)
    identity=$(frr_lifecycle_proc_identity "$pid") || identity=
    start=${identity##*:}
    {
        printf 'package=edgeos-frr-runtime\n'
        printf 'operation=%s\n' "$operation"
        printf 'version=%s\n' "$version"
        printf 'pid=%s\n' "$pid"
        printf 'boot-id=%s\n' "$boot"
        printf 'starttime=%s\n' "$start"
        printf 'started=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)"
    } >"$tmp" || {
        exec 9>&-
        frr_lifecycle_fail "cannot write $tmp"
    }
    mv -f "$tmp" "$marker" || {
        rm -f "$tmp"
        exec 9>&-
        frr_lifecycle_fail "cannot install $marker"
    }
    exec 9>&-
}

frr_lifecycle_end()
{
    operation=${1:-unknown}
    rundir=$(frr_lifecycle_rundir)
    [ -d "$rundir" ] || return 0
    lock="$rundir/.lifecycle.lock"
    marker="$rundir/.lifecycle.package"

    command -v flock >/dev/null 2>&1 ||
        frr_lifecycle_fail "flock is required to release package lifecycle state"

    exec 9>>"$lock" || frr_lifecycle_fail "cannot open $lock"
    if ! flock -n -x 9; then
        exec 9>&-
        frr_lifecycle_fail "an active consumer holds $lock; refusing to clear lifecycle state"
    fi
    rm -f "$marker"
    exec 9>&-
    : "$operation"
}

# Purge removes only empty package-created directories.  The lifecycle lock
# file is deliberately retained: removing it while a consumer might open it
# would create a second lock inode and break mutual exclusion.  A later
# install reuses the same lock.
frr_lifecycle_purge()
{
    operation=${1:-purge}
    rundir=$(frr_lifecycle_rundir)
    [ -d "$rundir" ] || return 0
    lock="$rundir/.lifecycle.lock"
    marker="$rundir/.lifecycle.package"
    consumers=$(frr_lifecycle_consumers_dir)

    command -v flock >/dev/null 2>&1 ||
        frr_lifecycle_fail "flock is required to purge package lifecycle state"

    exec 9>>"$lock" || frr_lifecycle_fail "cannot open $lock"
    if ! flock -n -x 9; then
        exec 9>&-
        frr_lifecycle_fail "an active consumer holds $lock; refusing to purge lifecycle state"
    fi
    if frr_lifecycle_instance_locks_active; then
        exec 9>&-
        frr_lifecycle_fail "an instance lock is held; refusing to purge lifecycle state"
    fi
    if frr_lifecycle_records_active; then
        exec 9>&-
        frr_lifecycle_fail "a live consumer record exists; refusing to purge lifecycle state"
    fi
    frr_lifecycle_cleanup_stale_records
    rm -f "$consumers"/*.lock 2>/dev/null || true
    rm -f "$marker"
    for d in "$rundir"/frr/* "$rundir"/lib/frr/*; do
        [ -d "$d" ] && rmdir "$d" 2>/dev/null || true
    done
    rmdir "$rundir/frr" "$rundir/lib/frr" "$rundir/lib" 2>/dev/null || true
    rmdir "$rundir/.lifecycle.consumers" 2>/dev/null || true
    rm -f "$rundir"/.lifecycle.package.* 2>/dev/null || true
    exec 9>&-
    : "$operation"
}
