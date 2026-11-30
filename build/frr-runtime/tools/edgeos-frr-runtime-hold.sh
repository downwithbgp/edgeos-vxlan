#!/bin/sh
# shellcheck disable=SC2015,SC2086,SC2181
# edgeos-frr-runtime-hold -- hold the runtime consumer lock while a routing
# instance runs.
#
# This helper is the runtime-consumer contract implementation.  It resolves a
# compatible installed runtime, creates the private instance directories,
# takes a shared lock that blocks package upgrade/removal, and supervises the
# consumer's instance process for as long as that process runs.  It does not
# start any FRR daemon itself; the consumer command owns daemon selection.
#
# The runtime manifest is parsed as data.  It is never sourced or evaluated.
set -eu

PROG=${0##*/}
DEFAULT_CURRENT=/usr/lib/edgeos-frr/current
RUNDIR_DEFAULT=/run/edgeos-frr
ROOT=${EDGEOS_FRR_ROOT:-}
INSTANCE=
RUNTIME_PREFIX=$DEFAULT_CURRENT
EXPECT_VERSION=
EXPECT_PROFILE=
MODE=run
COMMAND=

usage()
{
    cat <<EOF
Usage: $PROG --instance NAME [options] -- COMMAND [ARG...]
       $PROG --recover
       $PROG --help

Options:
  --instance NAME        Instance identity (letters, digits, '_' and '-')
  --runtime-prefix DIR   Installed runtime prefix (default: $DEFAULT_CURRENT)
  --expect-version V     Refuse a package version other than V
  --expect-profile P     Refuse a target profile other than P
  --recover              Remove a stale package-lifecycle marker after
                         verifying that no consumer and no package operation
                         is active
  -h, --help             Show this help

The helper holds a shared lock on /run/edgeos-frr/.lifecycle.lock for the
lifetime of COMMAND.  The package maintainer scripts take the corresponding
exclusive lock and create a marker file for the duration of a package
transaction.  A consumer must keep this helper (or an equivalent holder of
the same lock) running while any daemon of the instance is active.
EOF
}

fail()
{
    printf '%s: %s\n' "$PROG" "$*" >&2
    exit 1
}

# Parse a single manifest key without evaluating the file.
manifest_get()
{
    key=$1
    [ -r "$MANIFEST" ] || return 1
    awk -v k="$key" '
        /^[ \t]*#/ { next }
        /^[ \t]*$/ { next }
        {
            eq = index($0, "=")
            if (eq == 0) exit 2
            this = substr($0, 1, eq - 1)
            if (this == k) {
                v = substr($0, eq + 1)
                sub(/[ \t]+$/, "", v)
                print v
                found = 1
                exit
            }
        }
        END { if (!found) exit 1 }
    ' "$MANIFEST"
}

manifest_require()
{
    value=$(manifest_get "$1") || fail "runtime manifest has no $1"
    case "$value" in
        ''|*[!A-Za-z0-9._+~@:/=,-]*) fail "unsafe or empty manifest value for $1" ;;
    esac
    printf '%s\n' "$value"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --instance)
            [ $# -ge 2 ] || fail "--instance requires a value"
            INSTANCE=$2
            shift 2
            ;;
        --runtime-prefix)
            [ $# -ge 2 ] || fail "--runtime-prefix requires a value"
            RUNTIME_PREFIX=$2
            shift 2
            ;;
        --expect-version)
            [ $# -ge 2 ] || fail "--expect-version requires a value"
            EXPECT_VERSION=$2
            shift 2
            ;;
        --expect-profile)
            [ $# -ge 2 ] || fail "--expect-profile requires a value"
            EXPECT_PROFILE=$2
            shift 2
            ;;
        --recover)
            MODE=recover
            shift
            ;;
        --)
            shift
            break
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            fail "unknown option: $1"
            ;;
    esac
done

RUNDIR="$ROOT$RUNDIR_DEFAULT"
LOCK="$RUNDIR/.lifecycle.lock"
MARKER="$RUNDIR/.lifecycle.package"
CONSUMERS="$RUNDIR/.lifecycle.consumers"

if [ "$MODE" = recover ]; then
    [ -d "$RUNDIR" ] || fail "runtime directory does not exist: $RUNDIR"
    [ -e "$LOCK" ] || fail "lifecycle lock does not exist"
    exec 9>"$LOCK"
    if ! flock -n -x 9; then
        exec 9>&-
        fail "a consumer or package operation is active; refusing recovery"
    fi
    if [ ! -e "$MARKER" ]; then
        printf '%s: no stale package marker\n' "$PROG"
        exit 0
    fi
    owner_pid=$(awk -F= '$1 == "pid" { print $2 }' "$MARKER" 2>/dev/null || true)
    case "$owner_pid" in
        ''|*[!0-9]*) owner_pid= ;;
    esac
    if [ -n "$owner_pid" ] && kill -0 "$owner_pid" 2>/dev/null; then
        fail "package marker owner pid $owner_pid is still alive; refusing recovery"
    fi
    rm -f "$MARKER"
    printf '%s: removed stale package marker\n' "$PROG"
    exit 0
fi

[ -n "$INSTANCE" ] || fail "--instance is required"
[ $# -gt 0 ] || fail "a command is required after --"
case "$INSTANCE" in
    [A-Za-z0-9]* ) ;;
    *) fail "invalid instance name: $INSTANCE" ;;
esac
case "$INSTANCE" in
    *[!A-Za-z0-9_-]*) fail "invalid instance name: $INSTANCE" ;;
esac
[ "${#INSTANCE}" -le 32 ] || fail "instance name is too long"

# Resolve the runtime prefix.  `current` is a package-owned relative symlink.
if [ -L "$ROOT$RUNTIME_PREFIX" ] || [ -e "$ROOT$RUNTIME_PREFIX" ]; then
    :
else
    fail "runtime prefix does not exist: $RUNTIME_PREFIX"
fi
if [ "$RUNTIME_PREFIX" = "$DEFAULT_CURRENT" ] && [ -L "$ROOT$RUNTIME_PREFIX" ]; then
    target=$(readlink "$ROOT$RUNTIME_PREFIX")
    case "$target" in
        /*) fail "current must be a relative version link" ;;
    esac
    RUNTIME_PREFIX="$DEFAULT_CURRENT/../$target"
fi
# Normalise the lexical path without requiring readlink -f.
RUNTIME_PREFIX=$(printf '%s\n' "$RUNTIME_PREFIX" | awk '
    {
        n = split($0, p, "/")
        out = ""
        for (i = 1; i <= n; i++) {
            if (p[i] == "" || p[i] == ".") continue
            if (p[i] == "..") {
                sub(/\/[^\/]*$/, "", out)
                continue
            }
            out = out "/" p[i]
        }
        print (out == "" ? "/" : out)
    }')

MANIFEST="$ROOT$RUNTIME_PREFIX/share/edgeos-frr-runtime.manifest"
[ -r "$MANIFEST" ] || fail "runtime manifest not found under $RUNTIME_PREFIX"
FORMAT=$(manifest_require runtime-format)
[ "$FORMAT" = 1 ] || fail "unsupported runtime format: $FORMAT"
PACKAGE_VERSION=$(manifest_require package-version)
PROFILE=$(manifest_require target-profile)
MANIFEST_PREFIX=$(manifest_require runtime-prefix)
[ "$MANIFEST_PREFIX" = "$RUNTIME_PREFIX" ] ||
    fail "manifest prefix $MANIFEST_PREFIX does not match resolved prefix $RUNTIME_PREFIX"
[ -z "$EXPECT_VERSION" ] || [ "$PACKAGE_VERSION" = "$EXPECT_VERSION" ] ||
    fail "runtime package version $PACKAGE_VERSION != expected $EXPECT_VERSION"
[ -z "$EXPECT_PROFILE" ] || [ "$PROFILE" = "$EXPECT_PROFILE" ] ||
    fail "runtime target profile $PROFILE != expected $EXPECT_PROFILE"

BIN_DIR=$(manifest_require bin-dir)
LIB_DIR=$(manifest_require lib-dir)
YANG_DIR=$(manifest_require yang-dir)
CONFIG_DIR=$(manifest_require config-dir)
DAEMONS=$(manifest_require daemons)
MANAGEMENT=$(manifest_require management-executables)
for exe in $(printf '%s\n' "$DAEMONS" | tr ',' ' ') $(printf '%s\n' "$MANAGEMENT" | tr ',' ' '); do
    [ -x "$ROOT$BIN_DIR/$exe" ] || fail "manifest executable is missing or not executable: $exe"
done
[ -x "$ROOT$BIN_DIR/vtysh" ] || fail "vtysh is missing from $BIN_DIR"

mkdir -p "$RUNDIR" "$CONSUMERS" || fail "cannot create $RUNDIR"
chmod 0755 "$RUNDIR" "$CONSUMERS" 2>/dev/null || true
if [ ! -e "$LOCK" ]; then
    (umask 022; : >"$LOCK") || fail "cannot create lifecycle lock"
fi
chmod 0644 "$LOCK" 2>/dev/null || true

# Block package upgrade/removal for the lifetime of this process.  The lock
# is associated with the open file description inherited by the child; it is
# released only when every holder exits.
exec 9>"$LOCK" || fail "cannot open lifecycle lock"
if ! flock -n -s 9; then
    exec 9>&-
    fail "a package lifecycle operation is in progress; refusing to start $INSTANCE"
fi
if [ -e "$MARKER" ]; then
    exec 9>&-
    fail "a package lifecycle operation is in progress (marker present); refusing to start $INSTANCE"
fi

# Per-instance activation directory: atomic duplicate protection and stale
# recovery.  The global shared lock already excludes package operations.
ACTIVE="$CONSUMERS/$INSTANCE.active"
if ! mkdir "$ACTIVE" 2>/dev/null; then
    stale_pid=$(awk -F= '$1 == "pid" { print $2 }' "$ACTIVE/record" 2>/dev/null || true)
    case "$stale_pid" in
        ''|*[!0-9]*) stale_pid= ;;
    esac
    if [ -n "$stale_pid" ] && kill -0 "$stale_pid" 2>/dev/null; then
        exec 9>&-
        fail "instance $INSTANCE is already active (pid $stale_pid)"
    fi
    rm -rf "$ACTIVE"
    mkdir "$ACTIVE" 2>/dev/null || {
        exec 9>&-
        fail "cannot activate instance $INSTANCE"
    }
fi

INSTANCE_RUN="$ROOT$RUNDIR_DEFAULT/frr/$INSTANCE"
INSTANCE_LIB="$ROOT$RUNDIR_DEFAULT/lib/frr/$INSTANCE"
umask 0077
mkdir -p "$INSTANCE_RUN" "$INSTANCE_LIB" || {
    rm -rf "$ACTIVE"
    exec 9>&-
    fail "cannot create instance directories for $INSTANCE"
}
chmod 0750 "$INSTANCE_RUN" "$INSTANCE_LIB" 2>/dev/null || true

STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
{
    printf 'instance=%s\n' "$INSTANCE"
    printf 'pid=%s\n' "$$"
    printf 'started=%s\n' "$STARTED"
    printf 'runtime-prefix=%s\n' "$RUNTIME_PREFIX"
    printf 'package-version=%s\n' "$PACKAGE_VERSION"
} >"$ACTIVE/record"
chmod 0640 "$ACTIVE/record" 2>/dev/null || true

EDGEOS_FRR_RUNTIME_PREFIX=$RUNTIME_PREFIX
EDGEOS_FRR_BIN_DIR=$BIN_DIR
EDGEOS_FRR_LIB_DIR=$LIB_DIR
EDGEOS_FRR_YANG_DIR=$YANG_DIR
EDGEOS_FRR_CONFIG_DIR=$CONFIG_DIR
EDGEOS_FRR_MANIFEST=$RUNTIME_PREFIX/share/edgeos-frr-runtime.manifest
EDGEOS_FRR_INSTANCE=$INSTANCE
EDGEOS_FRR_RUN_DIR=${INSTANCE_RUN#"$ROOT"}
EDGEOS_FRR_LIBSTATE_DIR=${INSTANCE_LIB#"$ROOT"}
EDGEOS_FRR_PACKAGE_VERSION=$PACKAGE_VERSION
export EDGEOS_FRR_RUNTIME_PREFIX EDGEOS_FRR_BIN_DIR EDGEOS_FRR_LIB_DIR \
    EDGEOS_FRR_YANG_DIR EDGEOS_FRR_CONFIG_DIR EDGEOS_FRR_MANIFEST \
    EDGEOS_FRR_INSTANCE EDGEOS_FRR_RUN_DIR EDGEOS_FRR_LIBSTATE_DIR \
    EDGEOS_FRR_PACKAGE_VERSION
export PATH="$BIN_DIR:$PATH"

child=
cleanup()
{
    [ -n "$child" ] && kill -TERM "$child" 2>/dev/null || true
    rm -rf "$ACTIVE"
}
trap cleanup EXIT
trap 'kill -TERM "$child" 2>/dev/null || true' TERM INT HUP

# Run the consumer command as the supervised instance process.
"$@" &
child=$!
status=0
while :; do
    if wait "$child"; then
        status=0
    else
        status=$?
    fi
    kill -0 "$child" 2>/dev/null || break
done
exit "$status"
