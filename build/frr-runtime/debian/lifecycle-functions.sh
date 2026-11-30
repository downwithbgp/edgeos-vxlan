#
# edgeos-frr-runtime active-consumer lifecycle guard.
#
# The package and every consumer share a lock and a transaction marker under
# /run/edgeos-frr.  A consumer holds a shared lock for the lifetime of its
# instance; a package operation takes the exclusive lock and leaves a marker
# present for the whole unpack/configure/remove window.  Consumer activation
# refuses to start while the marker exists.  The protocol closes the gap
# between a preinst check and a later unpack/removal stage.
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
    chmod 0755 "$rundir" 2>/dev/null || true
}

frr_lifecycle_marker_owner_alive()
{
    marker=$1
    owner=$(awk -F= '$1 == "pid" { print $2 }' "$marker" 2>/dev/null || true)
    case "$owner" in
        ''|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$owner" 2>/dev/null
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

    exec 9>"$lock" || frr_lifecycle_fail "cannot open $lock"
    if ! flock -n -x 9; then
        exec 9>&-
        frr_lifecycle_fail "an active consumer holds $lock; refusing $operation"
    fi
    if [ -e "$marker" ] && frr_lifecycle_marker_owner_alive "$marker"; then
        exec 9>&-
        frr_lifecycle_fail "another package lifecycle operation is active; refusing $operation"
    fi

    umask 022
    {
        printf 'package=edgeos-frr-runtime\n'
        printf 'operation=%s\n' "$operation"
        printf 'version=%s\n' "$version"
        printf 'pid=%s\n' "$$"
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

    exec 9>"$lock" || frr_lifecycle_fail "cannot open $lock"
    if ! flock -n -x 9; then
        exec 9>&-
        frr_lifecycle_fail "an active consumer holds $lock; refusing to clear lifecycle state"
    fi
    rm -f "$marker"
    exec 9>&-
    : "$operation"
}

frr_lifecycle_purge_rundir()
{
    command -v flock >/dev/null 2>&1 || return 0
    rundir=$(frr_lifecycle_rundir)
    [ -d "$rundir" ] || return 0
    # Remove only empty package-created directories.  A socket, pid file or
    # other non-empty consumer state is left in place.
    for d in "$rundir"/frr/* "$rundir"/lib/frr/*; do
        [ -d "$d" ] && rmdir "$d" 2>/dev/null || true
    done
    rmdir "$rundir/frr" "$rundir/lib/frr" "$rundir/lib" 2>/dev/null || true
    rmdir "$rundir/.lifecycle.consumers" 2>/dev/null || true
    rm -f "$rundir/.lifecycle.lock" "$rundir"/.lifecycle.package.* 2>/dev/null || true
    rmdir "$rundir" 2>/dev/null || true
}
