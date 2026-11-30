#!/bin/sh
# shellcheck disable=SC2015,SC2086,SC2181
# edgeos-frr-runtime-hold -- hold the runtime consumer locks while a routing
# instance runs.
#
# This helper is the runtime-consumer contract implementation.  It resolves a
# compatible installed runtime, verifies its payload, creates the private
# instance directories, takes a shared global lock and an exclusive
# per-instance lock, and supervises the consumer's instance process for as
# long as that process runs.  It does not start any FRR daemon itself; the
# consumer command owns daemon selection.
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
  --recover              Clear a stale package-lifecycle marker after
                         verifying that no consumer lock or live record and
                         no package operation is active
  -h, --help             Show this help

The helper holds a shared lock on /run/edgeos-frr/.lifecycle.lock and an
exclusive lock on /run/edgeos-frr/.lifecycle.consumers/<instance>.lock for
the lifetime of COMMAND.  The package maintainer scripts take the global
exclusive lock and create a marker file for the duration of a package
transaction.  A consumer must keep this helper (or an equivalent holder of
both locks) running while any daemon of the instance is active.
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
        BEGIN { found = 0; bad = 0 }
        /^[ \t]*#/ { next }
        /^[ \t]*$/ { next }
        {
            eq = index($0, "=")
            if (eq == 0) { bad = 1; exit }
            this = substr($0, 1, eq - 1)
            if (this == k) {
                v = substr($0, eq + 1)
                sub(/[ \t]+$/, "", v)
                print v
                found = 1
                exit
            }
        }
        END { if (bad) exit 2; if (!found) exit 1 }
    ' "$MANIFEST"
}

manifest_require()
{
    value=$(manifest_get "$1") || fail "runtime manifest has no usable $1"
    case "$value" in
        ''|*[!A-Za-z0-9._+~@:/=,-]*) fail "unsafe or empty manifest value for $1" ;;
    esac
    printf '%s\n' "$value"
}

boot_id()
{
    cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf 'unknown\n'
}

proc_identity()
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
    printf '%s:%s\n' "$(boot_id)" "${20}"
}

process_matches()
{
    pid=$1
    boot=$2
    start=$3
    case "$pid" in
        ''|*[!0-9]*) return 1 ;;
    esac
    if [ -n "$boot" ] && [ -n "$start" ]; then
        current=$(proc_identity "$pid") || {
            kill -0 "$pid" 2>/dev/null
            return $?
        }
        [ "$current" = "$boot:$start" ]
        return $?
    fi
    kill -0 "$pid" 2>/dev/null
}

record_value()
{
    record=$1
    key=$2
    awk -F= -v k="$key" '$1 == k { print $2; exit }' "$record" 2>/dev/null || true
}

record_alive()
{
    record=$1
    for key in pid child-pid; do
        pid=$(record_value "$record" "$key")
        [ -n "$pid" ] || continue
        boot=$(record_value "$record" "$key-boot-id")
        start=$(record_value "$record" "$key-starttime")
        if process_matches "$pid" "$boot" "$start"; then
            return 0
        fi
    done
    return 1
}

instance_locks_active()
{
    [ -d "$CONSUMERS" ] || return 1
    for lock in "$CONSUMERS"/*.lock; do
        [ -e "$lock" ] || continue
        exec 7>>"$lock" || continue
        if ! flock -n -x 7; then
            exec 7>&-
            return 0
        fi
        exec 7>&-
    done
    return 1
}

records_active()
{
    [ -d "$CONSUMERS" ] || return 1
    for record in "$CONSUMERS"/*.active/record; do
        [ -e "$record" ] || continue
        record_alive "$record" && return 0
    done
    return 1
}

# Verify the payload manifest digest and every regular file, directory and
# symlink listed in it.  This rejects a half-installed or corrupted payload.
verify_payload()
{
    payload_rel=$1
    payload_sha=$2
    case "$payload_rel" in
        ''|/*|*..*) fail "unsafe payload manifest path: $payload_rel" ;;
    esac
    payload_file="$ROOT$RUNTIME_PREFIX/$payload_rel"
    [ -f "$payload_file" ] || fail "payload manifest is missing: $payload_rel"
    actual=$(sha256sum "$payload_file" | awk '{print $1}') ||
        fail "cannot hash payload manifest"
    [ "$actual" = "$payload_sha" ] ||
        fail "payload manifest digest mismatch"

    while IFS= read -r line; do
        case "$line" in
            '')
                continue
                ;;
            'dir - '*)
                path=${line#dir - }
                case "$path" in ''|/*|*..*) fail "unsafe payload path: $path" ;; esac
                [ -d "$ROOT$RUNTIME_PREFIX/$path" ] ||
                    fail "payload directory is missing: $path"
                ;;
            'symlink - '*)
                rest=${line#symlink - }
                path=${rest%% -> *}
                target=${rest#* -> }
                case "$path" in ''|/*|*..*) fail "unsafe payload path: $path" ;; esac
                [ -L "$ROOT$RUNTIME_PREFIX/$path" ] ||
                    fail "payload symlink is missing: $path"
                [ "$(readlink "$ROOT$RUNTIME_PREFIX/$path")" = "$target" ] ||
                    fail "payload symlink target mismatch: $path"
                ;;
            *' '*)
                sha=${line%% *}
                rest=${line#* }
                mode=${rest%% *}
                path=${rest#* }
                case "$sha" in ''|*[!0-9a-f]*) fail "invalid payload digest: $sha" ;; esac
                case "$mode" in ''|*[!0-7]*) fail "invalid payload mode: $mode" ;; esac
                case "$path" in ''|/*|*..*) fail "unsafe payload path: $path" ;; esac
                [ -f "$ROOT$RUNTIME_PREFIX/$path" ] ||
                    fail "payload file is missing: $path"
                actual=$(sha256sum "$ROOT$RUNTIME_PREFIX/$path" | awk '{print $1}') ||
                    fail "cannot hash payload file: $path"
                [ "$actual" = "$sha" ] ||
                    fail "payload digest mismatch: $path"
                ;;
            *)
                fail "malformed payload manifest line"
                ;;
        esac
    done <"$payload_file"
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
    command -v flock >/dev/null 2>&1 || fail "flock is required"
    exec 9>>"$LOCK" || fail "cannot open $LOCK"
    if ! flock -n -x 9; then
        exec 9>&-
        fail "a consumer or package operation is active; refusing recovery"
    fi
    if instance_locks_active; then
        exec 9>&-
        fail "a consumer instance lock is held; refusing recovery"
    fi
    if records_active; then
        exec 9>&-
        fail "a live consumer record exists; refusing recovery"
    fi
    if [ ! -e "$MARKER" ]; then
        exec 9>&-
        printf '%s: no stale package marker\n' "$PROG"
        exit 0
    fi
    owner_pid=$(record_value "$MARKER" pid)
    owner_boot=$(record_value "$MARKER" boot-id)
    owner_start=$(record_value "$MARKER" starttime)
    if process_matches "$owner_pid" "$owner_boot" "$owner_start"; then
        exec 9>&-
        fail "package marker owner is still alive; refusing recovery"
    fi
    rm -f "$MARKER"
    exec 9>&-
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
        /*|*/*) fail "current must be a relative version link" ;;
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
case "$RUNTIME_PREFIX" in
    /usr/lib/edgeos-frr/*) ;;
    *) fail "runtime prefix is outside /usr/lib/edgeos-frr: $RUNTIME_PREFIX" ;;
esac
case "$RUNTIME_PREFIX" in
    */current) fail "runtime prefix still names current" ;;
esac

MANIFEST="$ROOT$RUNTIME_PREFIX/share/edgeos-frr-runtime.manifest"
[ -r "$MANIFEST" ] || fail "runtime manifest not found under $RUNTIME_PREFIX"
FORMAT=$(manifest_require runtime-format)
[ "$FORMAT" = 1 ] || fail "unsupported runtime format: $FORMAT"
PACKAGE_VERSION=$(manifest_require package-version)
PROFILE=$(manifest_require target-profile)
MANIFEST_PREFIX=$(manifest_require runtime-prefix)
[ "$MANIFEST_PREFIX" = "$RUNTIME_PREFIX" ] ||
    fail "manifest prefix $MANIFEST_PREFIX does not match resolved prefix $RUNTIME_PREFIX"
ARCH=$(manifest_require architecture)
ISA=$(manifest_require isa)
ABI=$(manifest_require abi)
FLOAT_ABI=$(manifest_require float-abi)
INTERPRETER=$(manifest_require interpreter)
GLIBC_MAX=$(manifest_require glibc-max-required)
[ "$ARCH" = mipsel ] || fail "unexpected runtime architecture: $ARCH"
[ "$ISA" = mips32r2 ] || fail "unexpected runtime ISA: $ISA"
[ "$ABI" = o32 ] || fail "unexpected runtime ABI: $ABI"
[ "$FLOAT_ABI" = fpxx ] || fail "unexpected runtime FP ABI: $FLOAT_ABI"
[ "$INTERPRETER" = /lib/ld.so.1 ] || fail "unexpected runtime interpreter: $INTERPRETER"
[ -z "$EXPECT_VERSION" ] || [ "$PACKAGE_VERSION" = "$EXPECT_VERSION" ] ||
    fail "runtime package version $PACKAGE_VERSION != expected $EXPECT_VERSION"
[ -z "$EXPECT_PROFILE" ] || [ "$PROFILE" = "$EXPECT_PROFILE" ] ||
    fail "runtime target profile $PROFILE != expected $EXPECT_PROFILE"

BIN_DIR=$(manifest_require bin-dir)
LIB_DIR=$(manifest_require lib-dir)
YANG_DIR=$(manifest_require yang-dir)
CONFIG_DIR=$(manifest_require config-dir)
RUN_DIR=$(manifest_require run-dir)
PATHSPACE_RUN=$(manifest_require pathspace-run-dir)
PATHSPACE_LIB=$(manifest_require pathspace-libstate-dir)
DAEMONS=$(manifest_require daemons)
MANAGEMENT=$(manifest_require management-executables)
PAYLOAD_REL=$(manifest_require payload-manifest)
PAYLOAD_SHA=$(manifest_require payload-manifest-sha256)
for path in "$BIN_DIR" "$LIB_DIR" "$YANG_DIR" "$CONFIG_DIR"; do
    case "$path" in
        "$RUNTIME_PREFIX"/*) ;;
        *) fail "manifest path is outside the runtime prefix: $path" ;;
    esac
done
case "$RUN_DIR" in
    /run/*) ;;
    *) fail "manifest run directory is not under /run: $RUN_DIR" ;;
esac
case "$PATHSPACE_RUN" in
    "$RUN_DIR"/*) ;;
    *) fail "pathspace run directory is outside run-dir: $PATHSPACE_RUN" ;;
esac
case "$PATHSPACE_LIB" in
    "$RUN_DIR"/*) ;;
    *) fail "pathspace libstate directory is outside run-dir: $PATHSPACE_LIB" ;;
esac
for exe in $(printf '%s\n' "$DAEMONS" | tr ',' ' ') $(printf '%s\n' "$MANAGEMENT" | tr ',' ' '); do
    [ -x "$ROOT$BIN_DIR/$exe" ] || fail "manifest executable is missing or not executable: $exe"
done
[ -x "$ROOT$BIN_DIR/vtysh" ] || fail "vtysh is missing from $BIN_DIR"

# Production must see a fully installed package.  The test fixture sets
# EDGEOS_FRR_ROOT and provides its own installed-tree state.
if [ -z "$ROOT" ]; then
    command -v dpkg-query >/dev/null 2>&1 ||
        fail "dpkg-query is required to verify the installed runtime state"
    status=$(dpkg-query -W -f='${Status}' edgeos-frr-runtime 2>/dev/null || true)
    [ "$status" = "install ok installed" ] ||
        fail "runtime package state is not installed: ${status:-missing}"
fi

mkdir -p "$RUNDIR" "$CONSUMERS" || fail "cannot create $RUNDIR"
chmod 0700 "$RUNDIR" "$CONSUMERS" 2>/dev/null || true
if [ ! -e "$LOCK" ]; then
    (umask 022; : >"$LOCK") || fail "cannot create lifecycle lock"
fi
chmod 0600 "$LOCK" 2>/dev/null || true

# Block package upgrade/removal before reading the payload.  The global lock
# is associated with the open file description inherited by the child; it is
# released only when every holder exits.  It is taken before payload
# verification so a concurrent package operation cannot replace or remove
# files while they are being hashed.
exec 9>>"$LOCK" || fail "cannot open lifecycle lock"
if ! flock -n -s 9; then
    exec 9>&-
    fail "a package lifecycle operation is in progress; refusing to start $INSTANCE"
fi
if [ -e "$MARKER" ]; then
    exec 9>&-
    fail "a package lifecycle operation is in progress (marker present); refusing to start $INSTANCE"
fi

verify_payload "$PAYLOAD_REL" "$PAYLOAD_SHA"

# Per-instance exclusive lock: duplicate activation and package scans use the
# same lock, so a PID check is not the primary duplicate protection.
INSTANCE_LOCK="$CONSUMERS/$INSTANCE.lock"
exec 8>>"$INSTANCE_LOCK" || {
    exec 9>&-
    fail "cannot create instance lock for $INSTANCE"
}
if ! flock -n -x 8; then
    exec 8>&-
    exec 9>&-
    fail "instance $INSTANCE is already active"
fi

ACTIVE="$CONSUMERS/$INSTANCE.active"
if ! mkdir "$ACTIVE" 2>/dev/null; then
    stale_pid=$(record_value "$ACTIVE/record" pid)
    stale_boot=$(record_value "$ACTIVE/record" pid-boot-id)
    stale_start=$(record_value "$ACTIVE/record" pid-starttime)
    if [ -n "$stale_pid" ] && process_matches "$stale_pid" "$stale_boot" "$stale_start"; then
        exec 8>&-
        exec 9>&-
        fail "instance $INSTANCE is already active"
    fi
    rm -rf "$ACTIVE"
    mkdir "$ACTIVE" 2>/dev/null || {
        exec 8>&-
        exec 9>&-
        fail "cannot activate instance $INSTANCE"
    }
fi

INSTANCE_RUN="$ROOT$PATHSPACE_RUN/$INSTANCE"
INSTANCE_LIB="$ROOT$PATHSPACE_LIB/$INSTANCE"
umask 0077
mkdir -p "$INSTANCE_RUN" "$INSTANCE_LIB" || {
    rm -rf "$ACTIVE"
    exec 8>&-
    exec 9>&-
    fail "cannot create instance directories for $INSTANCE"
}
chmod 0750 "$INSTANCE_RUN" "$INSTANCE_LIB" 2>/dev/null || true

STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
pid=$$
pid_boot=$(boot_id)
pid_start=$(proc_identity "$pid") || pid_start=
pid_start=${pid_start##*:}
{
    printf 'instance=%s\n' "$INSTANCE"
    printf 'pid=%s\n' "$pid"
    printf 'pid-boot-id=%s\n' "$pid_boot"
    printf 'pid-starttime=%s\n' "$pid_start"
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
got_signal=0
cleanup()
{
    [ -n "$child" ] && kill -TERM "$child" 2>/dev/null || true
    # Release this process's instance lock and remove the activation record
    # only when no other process (a surviving child or daemon) holds it.
    exec 8>&- 2>/dev/null || true
    if exec 7>>"$INSTANCE_LOCK" 2>/dev/null; then
        if flock -n -x 7; then
            rm -rf "$ACTIVE"
        fi
        exec 7>&- 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'got_signal=1; kill -TERM "$child" 2>/dev/null || true' TERM INT HUP

# Run the consumer command as the supervised instance process.
"$@" &
child=$!
child_boot=$(boot_id)
child_identity=$(proc_identity "$child") || child_identity=
child_start=${child_identity##*:}
{
    printf 'instance=%s\n' "$INSTANCE"
    printf 'pid=%s\n' "$pid"
    printf 'pid-boot-id=%s\n' "$pid_boot"
    printf 'pid-starttime=%s\n' "$pid_start"
    printf 'child-pid=%s\n' "$child"
    printf 'child-pid-boot-id=%s\n' "$child_boot"
    printf 'child-pid-starttime=%s\n' "$child_start"
    printf 'started=%s\n' "$STARTED"
    printf 'runtime-prefix=%s\n' "$RUNTIME_PREFIX"
    printf 'package-version=%s\n' "$PACKAGE_VERSION"
} >"$ACTIVE/record"
chmod 0640 "$ACTIVE/record" 2>/dev/null || true

status=0
while :; do
    wait "$child"
    status=$?
    if [ "$got_signal" -eq 1 ]; then
        got_signal=0
        [ "$status" -eq 127 ] && break
        continue
    fi
    break
done
exit "$status"
