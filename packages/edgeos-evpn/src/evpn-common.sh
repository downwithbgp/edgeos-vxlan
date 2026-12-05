#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC2034
#
# evpn-common.sh -- shared constants and helpers for edgeos-evpn.
#
# This file is sourced by the reconciler, supervisor, watchdog, guard,
# service pre-check and operational wrappers.  It contains no top-level
# actions.  Persistent configuration is read from the EdgeOS configuration
# API; runtime files are parsed as data, never sourced.

EVPN_SCHEMA=1
EVPN_GATE_SCHEMA=2
EVPN_GATE_PROCEDURE=ix-d1-bridge-preservation-v1
EVPN_EXPECT_FIRMWARE=EdgeRouter.ER-e50.v3.0.1.5862409.250924.1407
EVPN_EXPECT_KERNEL=4.14.54-UBNT
EVPN_EXPECT_BRIDGE_MODULE_SHA=526f9ebe271fdc1ae43ec79903ca7fe900d10163529846674361b8174166c24d
EVPN_EXPECT_LIBVYATTA_CFG=1:1.0.18+t5862406.er.3.0.1.ef8cbcb
EVPN_TEST_MODE=${EVPN_TEST_MODE:-0}
EVPN_PLATFORM_PROFILE_DEFAULT=er-x-edgeos3.0.1-4.14.54-UBNT-mipsel
EVPN_PLATFORM_PROFILE=$EVPN_PLATFORM_PROFILE_DEFAULT
EVPN_GATE_FILE=/etc/edgeos-evpn/bridge-preservation.qualified
if [ "$EVPN_TEST_MODE" = 1 ]; then
    EVPN_PLATFORM_PROFILE=${EVPN_PLATFORM_PROFILE:-$EVPN_PLATFORM_PROFILE_DEFAULT}
    EVPN_GATE_FILE=${EVPN_BRIDGE_GATE_FILE:-$EVPN_GATE_FILE}
fi
EVPN_EXPECT_RUNTIME_VERSION=${EVPN_EXPECT_RUNTIME_VERSION:-10.7.1+edgeos3.0.1.e50-1}
EVPN_EXPECT_FRR_VERSION=${EVPN_EXPECT_FRR_VERSION:-10.7.1}
EVPN_DEFAULT_MTU=1430
EVPN_MTU_MIN=1280
EVPN_MTU_MAX=8024
EVPN_RECONCILE_DEADLINE=120
EVPN_MUTATION_GRACE=30
EVPN_SERVICE_HEALTH_DEADLINE=60
EVPN_STOP_DEADLINE=30
EVPN_STALE_HEARTBEAT=60
EVPN_RESTORE_WINDOW=60
# Test-only time compression.  These overrides are inert unless the harness
# explicitly sets EVPN_TEST_MODE=1; production always uses the constants above.
if [ "$EVPN_TEST_MODE" = 1 ]; then
    EVPN_RECONCILE_DEADLINE=${EVPN_TEST_RECONCILE_DEADLINE:-$EVPN_RECONCILE_DEADLINE}
    EVPN_MUTATION_GRACE=${EVPN_TEST_MUTATION_GRACE:-$EVPN_MUTATION_GRACE}
    EVPN_STALE_HEARTBEAT=${EVPN_TEST_STALE_HEARTBEAT:-$EVPN_STALE_HEARTBEAT}
    EVPN_RESTORE_WINDOW=${EVPN_TEST_RESTORE_DEADLINE:-$EVPN_RESTORE_WINDOW}
    EVPN_SERVICE_HEALTH_DEADLINE=${EVPN_TEST_SERVICE_HEALTH_DEADLINE:-$EVPN_SERVICE_HEALTH_DEADLINE}
    EVPN_STOP_DEADLINE=${EVPN_TEST_STOP_DEADLINE:-$EVPN_STOP_DEADLINE}
    case "$EVPN_RESTORE_WINDOW" in
        '' | *[!0-9]*) EVPN_RESTORE_WINDOW=60 ;;
    esac
    [ "$EVPN_RESTORE_WINDOW" -gt 0 ] || EVPN_RESTORE_WINDOW=60
fi
EVPN_RECOVERY_ATTEMPTS=3
EVPN_RESTART_LIMIT=5
EVPN_RESTART_WINDOW=300
EVPN_GUARD_INTERVAL=5
EVPN_RESOURCE_WARN_PSS=$((48 * 1024))
EVPN_RESOURCE_STOP_PSS=$((64 * 1024))
EVPN_RESOURCE_STOP_RSS=$((96 * 1024))
EVPN_MEMAVAILABLE_FLOOR=$((40 * 1024))
EVPN_NAND_FLOOR=$((50 * 1024))
EVPN_CPU_STOP_PERCENT=50
EVPN_CPU_STOP_SECONDS=60
# Bounded post-readiness CPU settling.  The steady-state stop is not applied
# during this window; a higher hard cap still protects against a runaway.
EVPN_CPU_STARTUP_SETTLE=60
EVPN_CPU_STARTUP_STOP_SECONDS=30
EVPN_CPU_STARTUP_STOP_PERCENT=95
EVPN_LOG_STOP_BYTES=$((1024 * 1024))
EVPN_GUARD_DECISION_FILE=${EVPN_GUARD_DECISION_FILE:-/etc/edgeos-evpn/evidence/guard-decisions.log}
EVPN_GUARD_DECISION_MAX_BYTES=$((64 * 1024))
EVPN_PROC_ROOT=${EVPN_PROC_ROOT:-/proc}
EVPN_PROC_STAT=${EVPN_PROC_STAT:-/proc/stat}
# Linux USER_HZ on the supported 4.14.54-UBNT MIPS target is 100; keep the
# fallback so a missing getconf cannot change the accounting basis.
EVPN_CLK_TCK=${EVPN_CLK_TCK:-$(getconf CLK_TCK 2>/dev/null || echo 100)}
EVPN_CPU_CAPACITY=${EVPN_CPU_CAPACITY:-$(awk '/^processor/ { n++ } END { print (n ? n : 1) }' /proc/cpuinfo 2>/dev/null)}
[ -n "$EVPN_CPU_CAPACITY" ] || EVPN_CPU_CAPACITY=1
# Test-only clock, accounting and time compression.  These overrides are
# inert unless EVPN_TEST_MODE=1 was set before the file was sourced.
if [ "$EVPN_TEST_MODE" = 1 ]; then
    EVPN_GUARD_INTERVAL=${EVPN_TEST_GUARD_INTERVAL:-$EVPN_GUARD_INTERVAL}
    EVPN_CPU_STOP_PERCENT=${EVPN_TEST_CPU_STOP_PERCENT:-$EVPN_CPU_STOP_PERCENT}
    EVPN_CPU_STOP_SECONDS=${EVPN_TEST_CPU_STOP_SECONDS:-$EVPN_CPU_STOP_SECONDS}
    EVPN_CPU_STARTUP_SETTLE=${EVPN_TEST_CPU_STARTUP_SETTLE:-$EVPN_CPU_STARTUP_SETTLE}
    EVPN_CPU_STARTUP_STOP_SECONDS=${EVPN_TEST_CPU_STARTUP_STOP_SECONDS:-$EVPN_CPU_STARTUP_STOP_SECONDS}
    EVPN_CPU_STARTUP_STOP_PERCENT=${EVPN_TEST_CPU_STARTUP_STOP_PERCENT:-$EVPN_CPU_STARTUP_STOP_PERCENT}
    EVPN_CPU_CAPACITY=${EVPN_TEST_CPU_CAPACITY:-$EVPN_CPU_CAPACITY}
    EVPN_CLK_TCK=${EVPN_TEST_CLK_TCK:-$EVPN_CLK_TCK}
    EVPN_PROC_ROOT=${EVPN_TEST_PROC_ROOT:-$EVPN_PROC_ROOT}
    EVPN_PROC_STAT=${EVPN_TEST_PROC_STAT:-$EVPN_PROC_STAT}
    EVPN_GUARD_DECISION_FILE=${EVPN_TEST_GUARD_DECISION_FILE:-$EVPN_GUARD_DECISION_FILE}
fi
EVPN_UPTIME_FILE=${EVPN_UPTIME_FILE:-$EVPN_PROC_ROOT/uptime}
EVPN_MEMINFO_FILE=${EVPN_MEMINFO_FILE:-$EVPN_PROC_ROOT/meminfo}
if [ "$EVPN_TEST_MODE" = 1 ]; then
    EVPN_UPTIME_FILE=${EVPN_TEST_UPTIME_FILE:-$EVPN_UPTIME_FILE}
    EVPN_MEMINFO_FILE=${EVPN_TEST_MEMINFO_FILE:-$EVPN_MEMINFO_FILE}
fi

EVPN_LIBEXEC_DIR=${EVPN_LIBEXEC_DIR:-/opt/edgeos-evpn/libexec}
EVPN_STATE_ROOT=${EVPN_STATE_ROOT:-/run/edgeos-evpn}
EVPN_NETNS_DIR=${EVPN_NETNS_DIR:-/var/run/netns}
EVPN_RUNTIME_CURRENT=${EVPN_RUNTIME_CURRENT:-/usr/lib/edgeos-frr/current}
# FRR keeps each instance in its own pathspace under the shared runtime root.
# The product owns only evpn<N> pathspaces; the root, lifecycle records and
# foreign pathspaces must never be removed.
EVPN_FRR_RUNTIME_ROOT=${EVPN_FRR_RUNTIME_ROOT:-/run/edgeos-frr/frr}
EVPN_CLI_API=${EVPN_CLI_API:-/opt/vyatta/sbin/my_cli_shell_api}
# The configuration-session API (my_cli_shell_api) cannot list tagged nodes in
# op mode.  Operational commands use the session-independent active-config API.
EVPN_OP_API=${EVPN_OP_API:-/bin/cli-shell-api}
EVPN_IP=${EVPN_IP:-ip}
EVPN_BRIDGE=${EVPN_BRIDGE:-bridge}
EVPN_SYSTEMCTL=${EVPN_SYSTEMCTL:-systemctl}
EVPN_GROUP=${EVPN_GROUP:-vyattacfg}
EVPN_ADDR=${EVPN_ADDR:-$EVPN_LIBEXEC_DIR/evpn-addr}
EVPN_LOCK_WAIT=${EVPN_LOCK_WAIT:-5}

EVPN_LOCK_HELD=0
EVPN_OPERATION=
EVPN_GENERATION=
EVPN_INSTANCE=
EVPN_RESOLVE_SOURCE=
EVPN_CONFIG_READ=
EVPN_INSTANCE_DIR=
EVPN_NS=
EVPN_MACVLAN=
EVPN_RUNTIME_VERSION=
EVPN_RUNTIME_PROFILE=
EVPN_RUNTIME_BUILD_ID=
EVPN_RUNTIME_PAYLOAD_SHA=
EVPN_RUNTIME_FRR_VERSION=
EVPN_RUNTIME_PREFIX=
EVPN_PACKAGE_VERSION=
EVPN_PLATFORM_MTU=
EVPN_GATE_DETAIL=
EVPN_GATE_STATE=

evpn_log() {
    printf 'edgeos-evpn: %s\n' "$*" >&2
}

evpn_die() {
    printf 'edgeos-evpn: ERROR: %s\n' "$*" >&2
    exit 1
}

evpn_warn() {
    printf 'edgeos-evpn: WARNING: %s\n' "$*" >&2
}

evpn_reexec_root() {
    if [ "$EVPN_TEST_MODE" = 1 ]; then
        return 0
    fi
    if [ "$(id -u)" -eq 0 ]; then
        return 0
    fi
    command -v sudo >/dev/null 2>&1 ||
        evpn_die "root privileges are required and sudo is unavailable"
    exec sudo -n -- "$0" "$@"
}

evpn_run_priv() {
    # Never let a child inherit the instance-lock descriptor.  A child that
    # outlives the controller (a paced mutation, a helper that ignores
    # SIGTERM) would otherwise keep holding the lock and block the recovery
    # path that has to run after the controller is gone.
    if [ "$EVPN_TEST_MODE" = 1 ] || [ "$(id -u)" -eq 0 ]; then
        "$@" 9>&-
    else
        sudo -n -- "$@" 9>&-
    fi
}

evpn_valid_instance() {
    local inst=$1
    case "$inst" in
        evpn[0-9]*) ;;
        *) return 1 ;;
    esac
    case "$inst" in
        *[!A-Za-z0-9]*) return 1 ;;
    esac
    [ "${#inst}" -le 13 ] || return 1
    return 0
}

evpn_valid_vni() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 8 ] || return 1
    [ "$1" -ge 1 ] && [ "$1" -le 16777215 ]
}

evpn_valid_mtu() {
    case "$1" in
        '' | *[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge "$EVPN_MTU_MIN" ] && [ "$1" -le "$EVPN_MTU_MAX" ]
}

evpn_valid_bridge() {
    case "$1" in
        br[0-9]*) ;;
        *) return 1 ;;
    esac
    [ "${#1}" -le 15 ]
}

evpn_valid_asn() {
    "$EVPN_ADDR" validate-asn "$1" >/dev/null 2>&1
}

evpn_valid_router_id() {
    "$EVPN_ADDR" validate-router-id "$1" >/dev/null 2>&1
}

evpn_canon_ipv6() {
    "$EVPN_ADDR" canon "$1"
}

evpn_validate_vtep() {
    "$EVPN_ADDR" validate-vtep "$1"
}

evpn_validate_neighbor() {
    "$EVPN_ADDR" validate-neighbor "$1"
}

evpn_validate_gateway() {
    "$EVPN_ADDR" validate-gateway "$1"
}

evpn_validate_rd_rt() {
    "$EVPN_ADDR" validate-rd "$1" >/dev/null 2>&1
}

evpn_valid_rd_rt() {
    "$EVPN_ADDR" validate-rd "$1" >/dev/null 2>&1
}

evpn_split_prefix() {
    local out
    out=$("$EVPN_ADDR" split-prefix "$1") || return 1
    EVPN_PREFIX_ADDR=${out% *}
    EVPN_PREFIX_LEN=${out#* }
}

evpn_prefix_contains() {
    "$EVPN_ADDR" prefix-contains "$1" "$2" >/dev/null 2>&1
}

# ---------------------------------------------------------------- config API

evpn_cfg_exists() {
    local err rc=0
    err=$("$EVPN_CLI_API" exists "$@" 2>&1 >/dev/null) || rc=$?
    if [ "$rc" -eq 0 ]; then
        return 0
    fi
    if [ -n "$err" ]; then
        evpn_die "configuration API failure: $err"
    fi
    return 1
}

evpn_cfg_effective_exists() {
    local err rc=0
    err=$("$EVPN_CLI_API" existsEffective "$@" 2>&1 >/dev/null) || rc=$?
    if [ "$rc" -eq 0 ]; then
        return 0
    fi
    if [ -n "$err" ]; then
        evpn_die "configuration API failure: $err"
    fi
    return 1
}

evpn_cfg_value() {
    local err value rc=0
    err=$(mktemp "${TMPDIR:-/tmp}/evpn-api.XXXXXX") || return 1
    if value=$("$EVPN_CLI_API" returnValue "$@" 2>"$err"); then
        rm -f "$err"
        printf '%s' "$value"
        return 0
    fi
    if [ -s "$err" ]; then
        evpn_log "configuration API failure: $(cat "$err")"
        rm -f "$err"
        return 2
    fi
    rm -f "$err"
    return 1
}

evpn_cfg_values() {
    local err value rc=0
    err=$(mktemp "${TMPDIR:-/tmp}/evpn-api.XXXXXX") || return 1
    if value=$("$EVPN_CLI_API" returnValues "$@" 2>"$err"); then
        rm -f "$err"
        # The vendor API prints each multi-value leaf as a single-quoted
        # token, space-separated on one line.  Strip the quoting and emit one
        # value per line so callers can parse it like listNodes output.
        printf '%s\n' "$value" | tr -d "'" | tr ' ' '\n' | awk 'NF'
        return 0
    fi
    if [ -s "$err" ]; then
        evpn_log "configuration API failure: $(cat "$err")"
        rm -f "$err"
        return 2
    fi
    rm -f "$err"
    return 1
}

# Read an optional value list: absence is empty, an API diagnostic aborts.
evpn_cfg_values_optional() {
    local value rc=0
    value=$(evpn_cfg_values "$@") || rc=$?
    case "$rc" in
        0) printf '%s' "$value" ;;
        1) : ;;
        *) return 2 ;;
    esac
    return 0
}

# Enumerate tagged child nodes in the working configuration.  The vendor
# returnValues API returns the values of multi-value leaves only; a tagged
# node has no scalar value, so returnValues returns nothing for it.  The
# vendor listNodes API (cfgPathGetChildNodes) is the correct child/tag
# enumeration primitive.  It prints single-quoted tag values separated by
# spaces.
evpn_cfg_children() {
    local err out rc=0
    err=$(mktemp "${TMPDIR:-/tmp}/evpn-api.XXXXXX") || return 1
    if out=$("$EVPN_CLI_API" listNodes "$@" 2>"$err"); then
        rm -f "$err"
        printf '%s\n' "$out" | tr -d "'" | tr ' ' '\n' | awk 'NF'
        return 0
    fi
    if [ -s "$err" ]; then
        evpn_log "configuration API failure: $(cat "$err")"
        rm -f "$err"
        return 2
    fi
    rm -f "$err"
    return 1
}

evpn_cfg_children_optional() {
    local value rc=0
    value=$(evpn_cfg_children "$@") || rc=$?
    case "$rc" in
        0) printf '%s' "$value" ;;
        1) : ;;
        *) return 2 ;;
    esac
    return 0
}

# Enumerate EVPN instances in op mode.  The configuration-session listNodes
# API cannot be used here, so use the session-independent active-config
# command.  Its output is relative to the requested path ("set evpn0 ...").
evpn_op_instances() {
    local out
    out=$("$EVPN_OP_API" showConfig --show-active-only --show-commands protocols evpn 2>/dev/null) || return 1
    printf '%s\n' "$out" | awk '
        $1 == "set" && $2 ~ /^evpn[0-9]+$/ { print $2; next }
        $1 == "set" && $2 == "protocols" && $3 == "evpn" && $4 ~ /^evpn[0-9]+$/ { print $4 }
    ' | sort -u
}

# Enumerate runtime state directories.  This is only a fallback for an
# unavailable active-config API; it is not evidence that an instance is
# configured.
evpn_state_instances() {
    [ -d "$EVPN_STATE_ROOT" ] || return 1
    find "$EVPN_STATE_ROOT" -mindepth 1 -maxdepth 1 -type d -name 'evpn[0-9]*' \
        -printf '%f\n' 2>/dev/null | sort
}

# Resolve the operational instance without requiring a config session.
# Precedence: explicit EVPN_INSTANCE, active configuration, runtime state.
# EVPN_CONFIG_READ distinguishes a successfully-read empty configuration
# (deleted instance) from an unavailable API (runtime-state fallback).
evpn_resolve_instance() {
    local list count state
    EVPN_RESOLVE_SOURCE=
    EVPN_CONFIG_READ=0
    if [ -n "${EVPN_INSTANCE:-}" ]; then
        EVPN_RESOLVE_SOURCE=explicit
        return 0
    fi
    if list=$(evpn_op_instances 2>/dev/null); then
        EVPN_CONFIG_READ=1
    else
        list=
    fi
    count=$(awk 'NF { n++ } END { print n + 0 }' <<<"$list")
    if [ "$count" -eq 1 ]; then
        EVPN_INSTANCE=$(awk 'NF { print; exit }' <<<"$list")
        EVPN_RESOLVE_SOURCE=config
        return 0
    fi
    if [ "$count" -gt 1 ]; then
        evpn_die "more than one EVPN instance is configured; v1 supports one"
    fi
    state=$(evpn_state_instances 2>/dev/null | awk 'NF { print; exit }')
    if [ -n "$state" ]; then
        EVPN_INSTANCE=$state
        if [ "$EVPN_CONFIG_READ" = 1 ]; then
            # The active configuration was read and has no EVPN instance;
            # this is stale runtime state for a deleted instance.
            EVPN_RESOLVE_SOURCE=state_stale
        else
            EVPN_RESOLVE_SOURCE=state_unavailable
        fi
        return 0
    fi
    return 1
}

# Read a required value; an API failure aborts, absence returns 1.
evpn_cfg_required() {
    local value rc=0
    value=$(evpn_cfg_value "$@") || rc=$?
    case "$rc" in
        0) printf '%s' "$value"; return 0 ;;
        1) return 1 ;;
        *) evpn_die "cannot read required configuration node: $*" ;;
    esac
}

# Read an optional value: absence is empty, an API diagnostic aborts.
evpn_cfg_optional() {
    local value rc=0
    value=$(evpn_cfg_value "$@") || rc=$?
    case "$rc" in
        0) printf '%s' "$value" ;;
        1) : ;;
        *) evpn_die "cannot read optional configuration node: $*" ;;
    esac
    return 0
}

# ------------------------------------------------------------------- naming

evpn_vni_bridge() { printf 'vb%s' "$1"; }
evpn_vxlan_dev() { printf 'vxlan%s' "$1"; }
evpn_veth_ns() { printf 't%s' "$1"; }
evpn_veth_host() { printf 'e%st%s' "${EVPN_INSTANCE#evpn}" "$1"; }

evpn_derived_names_valid() {
    local vni name
    for name in "$EVPN_NS" "$EVPN_MACVLAN"; do
        [ "${#name}" -le 15 ] || return 1
    done
    for vni in "${VNIS[@]}"; do
        for name in "$(evpn_vni_bridge "$vni")" "$(evpn_vxlan_dev "$vni")" \
            "$(evpn_veth_ns "$vni")" "$(evpn_veth_host "$vni")"; do
            [ "${#name}" -le 15 ] || return 1
            case "$name" in
                *[!A-Za-z0-9_.-]*) return 1 ;;
            esac
        done
    done
    return 0
}

# ------------------------------------------------------------------- files

evpn_group_exists() {
    getent group "$EVPN_GROUP" >/dev/null 2>&1
}

evpn_secure_file() {
    local path=$1 mode=$2
    chmod "$mode" "$path" 2>/dev/null || return 1
    if [ "$(id -u)" -eq 0 ] && evpn_group_exists; then
        chown "root:$EVPN_GROUP" "$path" 2>/dev/null || return 1
    fi
    return 0
}

evpn_secure_dir() {
    local path=$1 mode=$2
    mkdir -p "$path" || return 1
    chmod "$mode" "$path" 2>/dev/null || return 1
    if [ "$(id -u)" -eq 0 ] && evpn_group_exists; then
        chown "root:$EVPN_GROUP" "$path" 2>/dev/null || return 1
    fi
    return 0
}

# Atomic single-file replacement.  This is filesystem atomicity only; it does
# not make a network operation atomic.
evpn_atomic_write() {
    local path=$1 mode=$2 content=$3 tmp dir
    dir=$(dirname "$path")
    mkdir -p "$dir" || return 1
    tmp=$(mktemp "$dir/.tmp.XXXXXX") || return 1
    if ! printf '%s' "$content" >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if ! evpn_secure_file "$tmp" "$mode"; then
        rm -f "$tmp"
        return 1
    fi
    sync "$tmp" 2>/dev/null || sync
    if ! mv -f "$tmp" "$path"; then
        rm -f "$tmp"
        return 1
    fi
    return 0
}

evpn_kv_get() {
    local file=$1 key=$2
    [ -r "$file" ] || return 1
    awk -F= -v k="$key" '
        $1 == k { sub(/^[^=]*=/, ""); print; found = 1; exit }
        END { if (!found) exit 1 }
    ' "$file"
}

# Replace or add one key in a key=value file atomically.
evpn_kv_set() {
    local file=$1 key=$2 value=$3 mode=$4 tmp
    tmp=$(mktemp "$(dirname "$file")/.kv.XXXXXX") || return 1
    if [ -r "$file" ]; then
        awk -F= -v k="$key" -v v="$value" '
            BEGIN { done = 0 }
            $1 == k { if (!done) { print k "=" v; done = 1 }; next }
            { print }
            END { if (!done) print k "=" v }
        ' "$file" >"$tmp" || { rm -f "$tmp"; return 1; }
    else
        printf '%s=%s\n' "$key" "$value" >"$tmp" || { rm -f "$tmp"; return 1; }
    fi
    evpn_secure_file "$tmp" "$mode" || { rm -f "$tmp"; return 1; }
    sync "$tmp" 2>/dev/null || sync
    mv -f "$tmp" "$file"
}

# --------------------------------------------------------------- processes

evpn_boot_id() {
    cat /proc/sys/kernel/random/boot_id 2>/dev/null || printf 'unknown\n'
}

evpn_proc_start() {
    local pid=$1 stat rest
    case "$pid" in
        '' | *[!0-9]*) return 1 ;;
    esac
    [ -r "/proc/$pid/stat" ] || return 1
    stat=$(cat "/proc/$pid/stat" 2>/dev/null) || return 1
    rest=${stat##*) }
    # shellcheck disable=SC2086
    set -- $rest
    [ $# -ge 20 ] || return 1
    printf '%s\n' "${20}"
}

evpn_proc_identity() {
    local pid=$1 start
    start=$(evpn_proc_start "$pid") || return 1
    printf '%s:%s\n' "$(evpn_boot_id)" "$start"
}

evpn_proc_matches() {
    local pid=$1 identity=$2
    [ -n "$identity" ] || return 1
    [ -n "$pid" ] || return 1
    [ "$(evpn_proc_identity "$pid" 2>/dev/null || true)" = "$identity" ]
}

# ------------------------------------------------------------------ state

evpn_state_init() {
    EVPN_INSTANCE=$1
    evpn_valid_instance "$EVPN_INSTANCE" || evpn_die "invalid EVPN instance: $EVPN_INSTANCE"
    EVPN_NS=$EVPN_INSTANCE
    EVPN_MACVLAN="$EVPN_INSTANCE-u"
    EVPN_INSTANCE_DIR="$EVPN_STATE_ROOT/$EVPN_INSTANCE"
    EVPN_LOCK_FILE="$EVPN_INSTANCE_DIR/lock"
    EVPN_STATE_FILE="$EVPN_INSTANCE_DIR/state"
    EVPN_AUTH_FILE="$EVPN_INSTANCE_DIR/auth"
    EVPN_WATCHDOG_FILE="$EVPN_INSTANCE_DIR/watchdog.state"
    EVPN_HEARTBEAT_FILE="$EVPN_INSTANCE_DIR/heartbeat"
    EVPN_DESIRED_FILE="$EVPN_INSTANCE_DIR/desired"
    EVPN_GENERATION_FILE="$EVPN_INSTANCE_DIR/current-generation"
    EVPN_GENERATION_INPUT="$EVPN_INSTANCE_DIR/generation-input"
    EVPN_INVENTORY_FILE="$EVPN_INSTANCE_DIR/inventory"
    EVPN_LASTGOOD_DIR="$EVPN_INSTANCE_DIR/last-good"
    EVPN_FRR_DIR="$EVPN_INSTANCE_DIR/frr"
    EVPN_READY_FILE="$EVPN_INSTANCE_DIR/ready"
    EVPN_HEALTH_FILE="$EVPN_INSTANCE_DIR/health"
    EVPN_DIAG_FILE="$EVPN_INSTANCE_DIR/diagnostics"
    EVPN_STOPPED_MARKER="$EVPN_INSTANCE_DIR/package-was-running"
    EVPN_INSTANCE_LOCK_HELD=0
}

# Positive ownership record for one FRR pathspace.  A directory name alone is
# not ownership: a foreign resource can occupy an evpn<N> path, and removing
# it would destroy evidence or another consumer's state.  The product writes
# this record before starting the instance's daemons and removes the
# pathspace only when the record names this instance and this product.
EVPN_FRR_OWNERSHIP_FILE=${EVPN_FRR_OWNERSHIP_FILE:-.edgeos-evpn-owned}

evpn_frr_runtime_owned() {
    local instance=${1:-${EVPN_INSTANCE:-}} root dir marker name product
    evpn_valid_instance "$instance" || return 1
    root=${EVPN_FRR_RUNTIME_ROOT:-/run/edgeos-frr/frr}
    [ -d "$root" ] && [ ! -L "$root" ] || return 1
    dir="$root/$instance"
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    marker="$dir/$EVPN_FRR_OWNERSHIP_FILE"
    [ -f "$marker" ] && [ ! -L "$marker" ] || return 1
    name=$(evpn_kv_get "$marker" instance 2>/dev/null) || return 1
    [ "$name" = "$instance" ] || return 1
    product=$(evpn_kv_get "$marker" product 2>/dev/null) || return 1
    [ "$product" = edgeos-evpn ] || return 1
    return 0
}

# Claim the pathspace created by edgeos-frr-runtime-hold.  A fresh empty
# directory is claimable; an existing marker is claimable only when it is
# already ours; a non-empty unowned directory or a foreign marker is a
# refusal.  The marker is written atomically before daemon startup.
evpn_frr_runtime_claim() {
    local instance=${1:-${EVPN_INSTANCE:-}} generation=${2:-} root dir marker
    evpn_valid_instance "$instance" || return 1
    root=${EVPN_FRR_RUNTIME_ROOT:-/run/edgeos-frr/frr}
    [ -d "$root" ] && [ ! -L "$root" ] || return 1
    dir="$root/$instance"
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    marker="$dir/$EVPN_FRR_OWNERSHIP_FILE"
    if [ -e "$marker" ] && ! evpn_frr_runtime_owned "$instance"; then
        printf 'edgeos-evpn: refusing to claim a foreign FRR pathspace marker: %s\n' "$marker" >&2
        return 1
    fi
    if [ ! -e "$marker" ] && [ -n "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]; then
        printf 'edgeos-evpn: refusing to claim a non-empty unowned FRR pathspace: %s\n' "$dir" >&2
        return 1
    fi
    evpn_atomic_write "$marker" 0640 "instance=$instance
product=edgeos-evpn
generation=$generation
claimed=$(date -u +%Y-%m-%dT%H:%M:%SZ)
" || return 1
    return 0
}

# Remove only one instance's *owned* FRR pathspace.  The shared /run/edgeos-frr
# root, its lifecycle lock/consumer records and every foreign pathspace are
# preserved.  The caller must have stopped the instance's daemons first.
evpn_frr_runtime_cleanup() {
    local instance=${1:-${EVPN_INSTANCE:-}} root dir
    evpn_valid_instance "$instance" || return 1
    root=${EVPN_FRR_RUNTIME_ROOT:-/run/edgeos-frr/frr}
    [ -d "$root" ] && [ ! -L "$root" ] || return 0
    dir="$root/$instance"
    case "$dir" in
        "$root"/evpn[0-9]*) ;;
        *) return 1 ;;
    esac
    [ -L "$dir" ] && return 0
    [ -d "$dir" ] || return 0
    if ! evpn_frr_runtime_owned "$instance"; then
        printf 'edgeos-evpn: refusing to remove unowned FRR pathspace %s\n' "$dir" >&2
        return 1
    fi
    rm -rf -- "$dir"
}

evpn_state_present() {
    [ -f "$EVPN_STATE_FILE" ]
}

evpn_state_get() {
    evpn_kv_get "$EVPN_STATE_FILE" "$1"
}

evpn_state_observed() {
    evpn_state_get observed 2>/dev/null || printf 'absent\n'
}

evpn_state_desired() {
    evpn_state_get desired 2>/dev/null || printf 'absent\n'
}

evpn_state_generation() {
    evpn_state_get generation 2>/dev/null || true
}

evpn_state_phase() {
    evpn_state_get phase 2>/dev/null || true
}

evpn_reset_state() {
    evpn_atomic_write "$EVPN_STATE_FILE" 0640 "$1" || evpn_die "cannot write state file"
}

evpn_update_state_field() {
    evpn_kv_set "$EVPN_STATE_FILE" "$1" "$2" 0640 ||
        evpn_die "cannot update state file"
}

evpn_state_begin() {
    local desired=$1 phase=$2 generation=$3 operation=$4 owner_pid=$5 owner_start=$6
    evpn_reset_state "instance=$EVPN_INSTANCE
schema=$EVPN_SCHEMA
desired=$desired
observed=prepared
generation=$generation
phase=$phase
operation=$operation
owner_pid=$owner_pid
owner_start=$owner_start
deadline=$7
last_good_generation=$(evpn_state_get last_good_generation 2>/dev/null || true)
namespace=$EVPN_NS
bridge_preservation=$(evpn_gate_state)
"
}

# ------------------------------------------------------------ authorization

evpn_lock_acquire() {
    evpn_secure_dir "$EVPN_INSTANCE_DIR" 0750 || evpn_die "cannot create state directory"
    exec 9>>"$EVPN_LOCK_FILE" || evpn_die "cannot open $EVPN_LOCK_FILE"
    if ! flock -w "$EVPN_LOCK_WAIT" -x 9; then
        # Close the probe descriptor.  Do not redirect stderr here: the
        # redirect would apply to the whole shell and silently discard the
        # rejection diagnostic that follows.
        exec 9>&-
        evpn_die "another EVPN operation holds the instance lock"
    fi
    EVPN_LOCK_HELD=1
}

evpn_lock_release() {
    if [ "$EVPN_LOCK_HELD" = 1 ]; then
        exec 9>&-
        EVPN_LOCK_HELD=0
    fi
}

evpn_lock_is_held() {
    # A separate open file description conflicts with our held lock; success
    # of this probe means no process holds the instance lock.
    if flock -n "$EVPN_LOCK_FILE" true 2>/dev/null; then
        return 1
    fi
    return 0
}

evpn_auth_get() {
    evpn_kv_get "$EVPN_AUTH_FILE" "$1"
}

evpn_auth_require() {
    local now deadline hard_stop status generation wpid wstart hb_mtime hb_gen
    [ "$EVPN_LOCK_HELD" = 1 ] || evpn_die "mutation authorization: instance lock not held"
    evpn_lock_is_held || evpn_die "mutation authorization: instance lock lost"
    [ -r "$EVPN_AUTH_FILE" ] || evpn_die "mutation authorization: record missing"
    status=$(evpn_auth_get status 2>/dev/null || true)
    [ "$status" = active ] || evpn_die "mutation authorization: status is ${status:-missing}"
    generation=$(evpn_auth_get generation 2>/dev/null || true)
    [ -n "$EVPN_GENERATION" ] || evpn_die "mutation authorization: caller generation missing"
    [ "$generation" = "$EVPN_GENERATION" ] ||
        evpn_die "mutation authorization: generation mismatch"
    now=$(date +%s)
    deadline=$(evpn_auth_get deadline 2>/dev/null || true)
    hard_stop=$(evpn_auth_get mutation_hard_stop 2>/dev/null || true)
    case "$deadline:$hard_stop" in
        *[!0-9:]* | :* | *:)
            evpn_die "mutation authorization: deadline is malformed"
            ;;
    esac
    [ "$now" -lt "$deadline" ] || evpn_die "mutation authorization: deadline expired"
    [ "$now" -lt "$hard_stop" ] || evpn_die "mutation authorization: hard stop expired"
    wpid=$(evpn_auth_get watchdog_pid 2>/dev/null || true)
    wstart=$(evpn_auth_get watchdog_start 2>/dev/null || true)
    evpn_proc_matches "$wpid" "$wstart" ||
        evpn_die "mutation authorization: watchdog is not alive"
    [ -r "$EVPN_HEARTBEAT_FILE" ] || evpn_die "mutation authorization: heartbeat missing"
    hb_mtime=$(stat -c %Y "$EVPN_HEARTBEAT_FILE" 2>/dev/null || true)
    case "$hb_mtime" in
        '' | *[!0-9]*) evpn_die "mutation authorization: heartbeat unreadable" ;;
    esac
    [ $((now - hb_mtime)) -le "$EVPN_STALE_HEARTBEAT" ] ||
        evpn_die "mutation authorization: heartbeat is stale"
    hb_gen=$(cat "$EVPN_HEARTBEAT_FILE" 2>/dev/null || true)
    [ "$hb_gen" = "$generation" ] ||
        evpn_die "mutation authorization: heartbeat generation mismatch"
    return 0
}

evpn_auth_write_active() {
    local op=$1 generation=$2 deadline=$3 hard_stop=$4
    evpn_atomic_write "$EVPN_AUTH_FILE" 0640 "instance=$EVPN_INSTANCE
operation=$op
generation=$generation
created_at=$(date +%s)
mutation_hard_stop=$hard_stop
deadline=$deadline
stale_interval=$EVPN_STALE_HEARTBEAT
owner_pid=$$
owner_start=$(evpn_proc_identity $$ 2>/dev/null || true)
watchdog_pid=
watchdog_start=
status=active
" || evpn_die "cannot write mutation authorization"
}

evpn_watchdog_start() {
    local op=$1 generation=$2 deadline=$3 hard_stop=$4 i wpid wident
    : >"$EVPN_HEARTBEAT_FILE" 2>/dev/null || true
    evpn_secure_file "$EVPN_HEARTBEAT_FILE" 0640 2>/dev/null || true
    if [ "$(id -u)" -eq 0 ] || [ "$EVPN_TEST_MODE" = 1 ]; then
        setsid "$EVPN_LIBEXEC_DIR/evpn-watchdog" \
            --instance "$EVPN_INSTANCE" --operation "$op" --generation "$generation" \
            --deadline "$deadline" --hard-stop "$hard_stop" \
            >/dev/null 2>&1 </dev/null 9>&- &
    else
        setsid sudo -n -- "$EVPN_LIBEXEC_DIR/evpn-watchdog" \
            --instance "$EVPN_INSTANCE" --operation "$op" --generation "$generation" \
            --deadline "$deadline" --hard-stop "$hard_stop" \
            >/dev/null 2>&1 </dev/null 9>&- &
    fi
    for i in $(seq 1 50); do
        if [ -r "$EVPN_WATCHDOG_FILE" ]; then
            wpid=$(evpn_kv_get "$EVPN_WATCHDOG_FILE" pid 2>/dev/null || true)
            wident=$(evpn_kv_get "$EVPN_WATCHDOG_FILE" identity 2>/dev/null || true)
            if evpn_proc_matches "$wpid" "$wident"; then
                break
            fi
        fi
        sleep 0.1
    done
    if [ -z "${wpid:-}" ] || [ -z "${wident:-}" ]; then
        evpn_die "watchdog did not start; refusing mutation"
    fi
    evpn_atomic_write "$EVPN_HEARTBEAT_FILE" 0640 "$generation
" || evpn_die "cannot publish initial heartbeat"
    if ! evpn_kv_set "$EVPN_AUTH_FILE" watchdog_pid "$wpid" 0640 ||
        ! evpn_kv_set "$EVPN_AUTH_FILE" watchdog_start "$wident" 0640; then
        evpn_die "cannot record watchdog identity"
    fi
    return 0
}

evpn_watchdog_stop() {
    local wpid wstart i
    wpid=$(evpn_auth_get watchdog_pid 2>/dev/null || true)
    wstart=$(evpn_auth_get watchdog_start 2>/dev/null || true)
    [ -n "$wpid" ] || return 0
    if evpn_proc_matches "$wpid" "$wstart"; then
        kill -TERM "$wpid" 2>/dev/null || true
        for i in $(seq 1 50); do
            kill -0 "$wpid" 2>/dev/null || return 0
            sleep 0.1
        done
        evpn_warn "watchdog $wpid did not exit after SIGTERM"
        return 1
    fi
    return 0
}

# Remaining seconds in the mutation authorization window, minus a reserve.
# Returns 1 when less than the reserve is left, so callers can stop a bounded
# retry loop *before* the independent watchdog terminates the owner.
evpn_mutation_window_remaining() {
    local reserve=${1:-0} now hard_stop
    [ "${EVPN_RESTORE_MODE:-0}" = 1 ] && return 0
    [ -r "$EVPN_AUTH_FILE" ] || return 1
    hard_stop=$(evpn_auth_get mutation_hard_stop 2>/dev/null || true)
    case "$hard_stop" in
        '' | *[!0-9]*) return 1 ;;
    esac
    now=$(date +%s)
    [ $((hard_stop - now)) -gt "$reserve" ]
}

evpn_auth_begin() {
    local op generation deadline hard_stop
    op=$1
    generation=$2
    EVPN_OPERATION=$op
    EVPN_GENERATION=$generation
    deadline=$(($(date +%s) + EVPN_RECONCILE_DEADLINE))
    hard_stop=$((deadline + EVPN_MUTATION_GRACE))
    evpn_auth_write_active "$op" "$generation" "$deadline" "$hard_stop"
    evpn_watchdog_start "$op" "$generation" "$deadline" "$hard_stop"
    evpn_auth_require
}

evpn_auth_end() {
    local status=$1
    if [ -r "$EVPN_AUTH_FILE" ]; then
        evpn_kv_set "$EVPN_AUTH_FILE" status "$status" 0640 2>/dev/null || true
    fi
    evpn_watchdog_stop || true
    EVPN_GENERATION=
    EVPN_OPERATION=
}

# ----------------------------------------------------------- runtime identity

evpn_manifest_get() {
    local file=$1 key=$2
    [ -r "$file" ] || return 1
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
    ' "$file"
}

evpn_runtime_identity() {
    local current=$EVPN_RUNTIME_CURRENT prefix target manifest format value
    if [ -L "$current" ]; then
        target=$(readlink "$current") || evpn_die "cannot read runtime current symlink"
        case "$target" in
            '' | /* | */*) evpn_die "runtime current is not a relative version link" ;;
        esac
        prefix="$(dirname "$current")/$target"
    elif [ -d "$current" ]; then
        prefix=$current
    else
        evpn_die "FRR runtime is not installed: $current"
    fi
    case "$prefix" in
        */current) evpn_die "runtime prefix still names current" ;;
    esac
    manifest="$prefix/share/edgeos-frr-runtime.manifest"
    [ -r "$manifest" ] || evpn_die "runtime manifest is missing: $manifest"
    format=$(evpn_manifest_get "$manifest" runtime-format) ||
        evpn_die "runtime manifest has no runtime-format"
    [ "$format" = 1 ] || evpn_die "unsupported runtime format: $format"
    EVPN_RUNTIME_PREFIX=$prefix
    EVPN_RUNTIME_VERSION=$(evpn_manifest_get "$manifest" package-version) ||
        evpn_die "runtime manifest has no package-version"
    EVPN_RUNTIME_PROFILE=$(evpn_manifest_get "$manifest" target-profile) ||
        evpn_die "runtime manifest has no target-profile"
    EVPN_RUNTIME_BUILD_ID=$(evpn_manifest_get "$manifest" build-identity) ||
        evpn_die "runtime manifest has no build-identity"
    EVPN_RUNTIME_PAYLOAD_SHA=$(evpn_manifest_get "$manifest" payload-manifest-sha256) ||
        evpn_die "runtime manifest has no payload-manifest-sha256"
    EVPN_RUNTIME_FRR_VERSION=$(evpn_manifest_get "$manifest" frr-version) ||
        evpn_die "runtime manifest has no frr-version"
    [ "$EVPN_RUNTIME_VERSION" = "$EVPN_EXPECT_RUNTIME_VERSION" ] ||
        evpn_die "runtime version $EVPN_RUNTIME_VERSION != expected $EVPN_EXPECT_RUNTIME_VERSION"
    [ "$EVPN_RUNTIME_PROFILE" = "$EVPN_PLATFORM_PROFILE" ] ||
        evpn_die "runtime profile $EVPN_RUNTIME_PROFILE != expected $EVPN_PLATFORM_PROFILE"
    [ "$EVPN_RUNTIME_FRR_VERSION" = "$EVPN_EXPECT_FRR_VERSION" ] ||
        evpn_die "runtime FRR version $EVPN_RUNTIME_FRR_VERSION != expected $EVPN_EXPECT_FRR_VERSION"
    [ -n "$EVPN_RUNTIME_BUILD_ID" ] || evpn_die "runtime build identity is empty"
    [ -n "$EVPN_RUNTIME_PAYLOAD_SHA" ] || evpn_die "runtime payload digest is empty"
    for value in architecture isa abi float-abi interpreter; do
        evpn_manifest_get "$manifest" "$value" >/dev/null ||
            evpn_die "runtime manifest has no $value"
    done
    [ "$(evpn_manifest_get "$manifest" architecture)" = mipsel ] ||
        evpn_die "unexpected runtime architecture"
    [ "$(evpn_manifest_get "$manifest" isa)" = mips32r2 ] ||
        evpn_die "unexpected runtime ISA"
    [ "$(evpn_manifest_get "$manifest" abi)" = o32 ] ||
        evpn_die "unexpected runtime ABI"
    [ "$(evpn_manifest_get "$manifest" float-abi)" = fpxx ] ||
        evpn_die "unexpected runtime FP ABI"
    [ "$(evpn_manifest_get "$manifest" interpreter)" = /lib/ld.so.1 ] ||
        evpn_die "unexpected runtime interpreter"
    for value in bin-dir lib-dir yang-dir config-dir; do
        evpn_manifest_get "$manifest" "$value" >/dev/null ||
            evpn_die "runtime manifest has no $value"
    done
}

evpn_package_version() {
    local value
    if [ -n "${EVPN_PACKAGE_VERSION_OVERRIDE:-}" ]; then
        EVPN_PACKAGE_VERSION=$EVPN_PACKAGE_VERSION_OVERRIDE
        return 0
    fi
    command -v dpkg-query >/dev/null 2>&1 ||
        evpn_die "dpkg-query is required to identify the EVPN package"
    value=$(dpkg-query -W -f='${Version}' edgeos-evpn 2>/dev/null) || value=
    [ -n "$value" ] || evpn_die "edgeos-evpn package state is not available"
    EVPN_PACKAGE_VERSION=$value
}

evpn_platform_mtu() {
    local value
    if [ "$EVPN_TEST_MODE" = 1 ] && [ -n "${EVPN_MTU_LIMIT:-}" ]; then
        case "$EVPN_MTU_LIMIT" in
            '' | *[!0-9]*) evpn_die "invalid EVPN_MTU_LIMIT" ;;
        esac
        EVPN_PLATFORM_MTU=$EVPN_MTU_LIMIT
        return 0
    fi
    if command -v ubnt-hal >/dev/null 2>&1; then
        value=$(ubnt-hal getMtu 2>/dev/null) || value=
        case "$value" in
            '' | *[!0-9]*) evpn_die "ubnt-hal getMtu returned an invalid value" ;;
        esac
        EVPN_PLATFORM_MTU=$value
        return 0
    fi
    evpn_die "cannot determine platform MTU: ubnt-hal getMtu is unavailable"
}

# --------------------------------------------------------------- bridge gate

evpn_file_uid() {
    if [ "$EVPN_TEST_MODE" = 1 ] && [ -n "${EVPN_TEST_FILE_UID:-}" ]; then
        printf '%s\n' "$EVPN_TEST_FILE_UID"
    else
        stat -c %u "$1"
    fi
}

evpn_gate_firmware_identity() {
    local value
    if [ "$EVPN_TEST_MODE" = 1 ] && [ -n "${EVPN_TEST_FIRMWARE_IDENTITY:-}" ]; then
        printf '%s\n' "$EVPN_TEST_FIRMWARE_IDENTITY"
        return 0
    fi
    [ -r /etc/version ] || return 1
    value=$(sed -n '1p' /etc/version 2>/dev/null) || return 1
    value=${value%$'\r'}
    value=${value#"${value%%[![:space:]]*}"}
    value=${value%"${value##*[![:space:]]}"}
    [ -n "$value" ] || return 1
    printf '%s\n' "$value"
}

evpn_gate_kernel_identity() {
    if [ "$EVPN_TEST_MODE" = 1 ] && [ -n "${EVPN_TEST_KERNEL_IDENTITY:-}" ]; then
        printf '%s\n' "$EVPN_TEST_KERNEL_IDENTITY"
    else
        uname -r
    fi
}

evpn_gate_kernel_build() {
    if [ "$EVPN_TEST_MODE" = 1 ] && [ -n "${EVPN_TEST_KERNEL_BUILD:-}" ]; then
        printf '%s\n' "$EVPN_TEST_KERNEL_BUILD"
    else
        uname -v
    fi
}

evpn_gate_bridge_engine_identity() {
    local module templates module_sha tree_sha
    if [ "$EVPN_TEST_MODE" = 1 ] && [ -n "${EVPN_TEST_BRIDGE_ENGINE_IDENTITY:-}" ]; then
        printf '%s\n' "$EVPN_TEST_BRIDGE_ENGINE_IDENTITY"
        return 0
    fi
    module="/lib/modules/$(uname -r)/kernel/net/bridge/bridge.ko"
    templates=/opt/vyatta/share/vyatta-cfg/templates/interfaces/bridge
    [ -f "$module" ] || return 1
    module_sha=$(sha256sum "$module" 2>/dev/null | awk '{print $1}') || return 1
    [ "$module_sha" = "$EVPN_EXPECT_BRIDGE_MODULE_SHA" ] || return 1
    [ -d "$templates" ] || return 1
    tree_sha=$(find "$templates" -type f -print 2>/dev/null | LC_ALL=C sort |
        while IFS= read -r f; do sha256sum "$f"; done |
        sha256sum | awk '{print $1}') || return 1
    [ -n "$tree_sha" ] || return 1
    printf 'module-sha256=%s;templates-sha256=%s\n' "$module_sha" "$tree_sha"
}

evpn_gate_config_engine_version() {
    local cfg lib sys
    if [ "$EVPN_TEST_MODE" = 1 ] && [ -n "${EVPN_TEST_CONFIG_ENGINE_VERSION:-}" ]; then
        printf '%s\n' "$EVPN_TEST_CONFIG_ENGINE_VERSION"
        return 0
    fi
    command -v dpkg-query >/dev/null 2>&1 || return 1
    cfg=$(dpkg-query -W -f='${Version}' vyatta-cfg 2>/dev/null) || return 1
    lib=$(dpkg-query -W -f='${Version}' libvyatta-cfg1 2>/dev/null) || return 1
    sys=$(dpkg-query -W -f='${Version}' vyatta-cfg-system 2>/dev/null) || return 1
    if [ -z "$cfg" ] || [ -z "$lib" ] || [ -z "$sys" ]; then
        return 1
    fi
    [ "$lib" = "$EVPN_EXPECT_LIBVYATTA_CFG" ] || return 1
    printf 'vyatta-cfg=%s;libvyatta-cfg1=%s;vyatta-cfg-system=%s\n' "$cfg" "$lib" "$sys"
}

evpn_gate_parse() {
    local file=$1
    awk '
        BEGIN {
            required["schema"] = 1
            required["platform-profile"] = 1
            required["firmware-identity"] = 1
            required["kernel-identity"] = 1
            required["kernel-build"] = 1
            required["bridge-engine-identity"] = 1
            required["config-engine-version"] = 1
            required["procedure-version"] = 1
            required["evidence-path"] = 1
            required["evidence-sha256"] = 1
            required["evidence-class"] = 1
            required["result"] = 1
            optional["qualified-at"] = 1
            optional["record"] = 1
            for (k in required) needed[k] = 1
        }
        {
            if ($0 == "") { bad = 1; exit }
            eq = index($0, "=")
            if (eq < 2) { bad = 1; exit }
            k = substr($0, 1, eq - 1)
            v = substr($0, eq + 1)
            if (k !~ /^[a-z0-9-]+$/ || v == "") { bad = 1; exit }
            if (!(k in required) && !(k in optional)) { bad = 1; exit }
            if (seen[k]++) { bad = 1; exit }
            if (k in needed) delete needed[k]
        }
        END {
            if (bad) exit 1
            for (k in needed) exit 1
            exit 0
        }
    ' "$file"
}

evpn_gate_evidence_root() {
    if [ "$EVPN_TEST_MODE" = 1 ]; then
        printf '%s/evidence\n' "$(dirname "$EVPN_GATE_FILE")"
    else
        printf '/etc/edgeos-evpn/evidence\n'
    fi
}

evpn_gate_evidence_ok() {
    local path=$1 want=$2 root mode size uid dir
    root=$(evpn_gate_evidence_root)
    case "$path" in
        "$root"/*) ;;
        *) EVPN_GATE_DETAIL="evidence-path is outside $root"; return 1 ;;
    esac
    case "/$path/" in
        *"/../"* | *"/./"*) EVPN_GATE_DETAIL="evidence-path contains a traversal component"; return 1 ;;
    esac
    if [ ! -d "$root" ] || [ -L "$root" ]; then
        EVPN_GATE_DETAIL="evidence directory is missing or a symlink"
        return 1
    fi
    if [ ! -f "$path" ] || [ -L "$path" ]; then
        EVPN_GATE_DETAIL="evidence file is missing, not regular, or a symlink"
        return 1
    fi
    uid=$(evpn_file_uid "$path" 2>/dev/null || true)
    [ "$uid" = 0 ] || { EVPN_GATE_DETAIL="evidence file is not root-owned"; return 1; }
    mode=$(stat -c %a "$path" 2>/dev/null || true)
    if [ -z "$mode" ] || [ $((8#$mode & 8#022)) -ne 0 ]; then
        EVPN_GATE_DETAIL="evidence file mode is unsafe"
        return 1
    fi
    size=$(stat -c %s "$path" 2>/dev/null || true)
    if [ -z "$size" ] || [ "$size" -gt 65536 ]; then
        EVPN_GATE_DETAIL="evidence file is missing or larger than 64 KiB"
        return 1
    fi
    [ "$(sha256sum "$path" 2>/dev/null | awk '{print $1}')" = "$want" ] || {
        EVPN_GATE_DETAIL="evidence digest mismatch"
        return 1
    }
    dir=$(dirname "$path")
    uid=$(evpn_file_uid "$dir" 2>/dev/null || true)
    [ "$uid" = 0 ] || { EVPN_GATE_DETAIL="evidence directory is not root-owned"; return 1; }
    mode=$(stat -c %a "$dir" 2>/dev/null || true)
    if [ -z "$mode" ] || [ $((8#$mode & 8#022)) -ne 0 ]; then
        EVPN_GATE_DETAIL="evidence directory mode is unsafe"
        return 1
    fi
    return 0
}

evpn_gate_state() {
    local file=$EVPN_GATE_FILE schema profile firmware kernel kernel_build bridge config \
        procedure evidence_path evidence_sha evidence_class result uid mode
    EVPN_GATE_DETAIL=
    if [ ! -e "$file" ]; then
        printf 'unqualified\n'
        return 0
    fi
    if [ -L "$file" ] || [ ! -f "$file" ]; then
        EVPN_GATE_DETAIL="record is a symlink or not a regular file"
        printf 'invalid\n'
        return 0
    fi
    uid=$(evpn_file_uid "$file" 2>/dev/null || true)
    mode=$(stat -c %a "$file" 2>/dev/null || true)
    if [ "$uid" != 0 ]; then
        EVPN_GATE_DETAIL="record is not root-owned"
        printf 'invalid\n'
        return 0
    fi
    if [ -z "$mode" ] || [ $((8#$mode & 8#022)) -ne 0 ]; then
        EVPN_GATE_DETAIL="record mode is unsafe"
        printf 'invalid\n'
        return 0
    fi
    if ! evpn_gate_parse "$file"; then
        EVPN_GATE_DETAIL="record is malformed, duplicated, unknown or missing fields"
        printf 'invalid\n'
        return 0
    fi
    schema=$(evpn_kv_get "$file" schema 2>/dev/null || true)
    [ "$schema" = "$EVPN_GATE_SCHEMA" ] || {
        EVPN_GATE_DETAIL="unsupported schema: ${schema:-missing}"
        printf 'invalid\n'
        return 0
    }
    profile=$(evpn_kv_get "$file" platform-profile 2>/dev/null || true)
    [ "$profile" = "$EVPN_PLATFORM_PROFILE" ] || {
        EVPN_GATE_DETAIL="platform profile mismatch"
        printf 'invalid\n'
        return 0
    }
    firmware=$(evpn_gate_firmware_identity) || {
        EVPN_GATE_DETAIL="firmware identity is unavailable"
        printf 'invalid\n'
        return 0
    }
    [ "$firmware" = "$EVPN_EXPECT_FIRMWARE" ] || {
        EVPN_GATE_DETAIL="live firmware is not the qualified firmware"
        printf 'invalid\n'
        return 0
    }
    kernel=$(evpn_gate_kernel_identity) || {
        EVPN_GATE_DETAIL="kernel identity is unavailable"
        printf 'invalid\n'
        return 0
    }
    [ "$kernel" = "$EVPN_EXPECT_KERNEL" ] || {
        EVPN_GATE_DETAIL="live kernel is not the qualified kernel"
        printf 'invalid\n'
        return 0
    }
    kernel_build=$(evpn_gate_kernel_build) || {
        EVPN_GATE_DETAIL="kernel build identity is unavailable"
        printf 'invalid\n'
        return 0
    }
    bridge=$(evpn_gate_bridge_engine_identity) || {
        EVPN_GATE_DETAIL="bridge engine identity is unavailable or does not match the baseline"
        printf 'invalid\n'
        return 0
    }
    config=$(evpn_gate_config_engine_version) || {
        EVPN_GATE_DETAIL="config engine identity is unavailable or does not match the baseline"
        printf 'invalid\n'
        return 0
    }
    [ "$(evpn_kv_get "$file" firmware-identity 2>/dev/null || true)" = "$firmware" ] || {
        EVPN_GATE_DETAIL="record firmware identity mismatch"
        printf 'invalid\n'
        return 0
    }
    [ "$(evpn_kv_get "$file" kernel-identity 2>/dev/null || true)" = "$kernel" ] || {
        EVPN_GATE_DETAIL="record kernel identity mismatch"
        printf 'invalid\n'
        return 0
    }
    [ "$(evpn_kv_get "$file" kernel-build 2>/dev/null || true)" = "$kernel_build" ] || {
        EVPN_GATE_DETAIL="record kernel build mismatch"
        printf 'invalid\n'
        return 0
    }
    [ "$(evpn_kv_get "$file" bridge-engine-identity 2>/dev/null || true)" = "$bridge" ] || {
        EVPN_GATE_DETAIL="record bridge engine identity mismatch"
        printf 'invalid\n'
        return 0
    }
    [ "$(evpn_kv_get "$file" config-engine-version 2>/dev/null || true)" = "$config" ] || {
        EVPN_GATE_DETAIL="record config engine identity mismatch"
        printf 'invalid\n'
        return 0
    }
    procedure=$(evpn_kv_get "$file" procedure-version 2>/dev/null || true)
    [ "$procedure" = "$EVPN_GATE_PROCEDURE" ] || {
        EVPN_GATE_DETAIL="unsupported qualification procedure: ${procedure:-missing}"
        printf 'invalid\n'
        return 0
    }
    evidence_class=$(evpn_kv_get "$file" evidence-class 2>/dev/null || true)
    result=$(evpn_kv_get "$file" result 2>/dev/null || true)
    if [ "$evidence_class" != H ] || [ "$result" != pass ]; then
        EVPN_GATE_DETAIL="evidence class/result is not H/pass"
        printf 'invalid\n'
        return 0
    fi
    evidence_path=$(evpn_kv_get "$file" evidence-path 2>/dev/null || true)
    evidence_sha=$(evpn_kv_get "$file" evidence-sha256 2>/dev/null || true)
    case "$evidence_sha" in
        *[!0-9a-f]*) EVPN_GATE_DETAIL="evidence digest is not a SHA-256 value"; printf 'invalid\n'; return 0 ;;
    esac
    [ "${#evidence_sha}" -eq 64 ] || {
        EVPN_GATE_DETAIL="evidence digest is not a SHA-256 value"
        printf 'invalid\n'
        return 0
    }
    evpn_gate_evidence_ok "$evidence_path" "$evidence_sha" || {
        printf 'invalid\n'
        return 0
    }
    printf 'qualified\n'
    return 0
}

# Capture the state without a command-substitution subshell so the reason in
# EVPN_GATE_DETAIL survives for diagnostics and status.
evpn_gate_state_read() {
    local tmp
    tmp=$(mktemp "${TMPDIR:-/tmp}/evpn-gate.XXXXXX") || return 1
    if ! evpn_gate_state >"$tmp"; then
        rm -f "$tmp" 2>/dev/null || true
        return 1
    fi
    EVPN_GATE_STATE=$(cat "$tmp")
    rm -f "$tmp" 2>/dev/null || true
    return 0
}

evpn_gate_require() {
    evpn_gate_state_read || evpn_die "cannot evaluate the bridge-preservation gate"
    [ "$EVPN_GATE_STATE" = qualified ] || evpn_die \
        "tenant activation is blocked: EdgeOS bridge-preservation gate is $EVPN_GATE_STATE${EVPN_GATE_DETAIL:+: $EVPN_GATE_DETAIL}. \
The EVPN veth attachment may be removed by vendor bridge reconciliation. \
A schema-2 hardware record (evidence class H) must install \
$EVPN_GATE_FILE; see docs/edgeos-evpn.md."
}

# --------------------------------------------------------------- generation

evpn_compute_generation() {
    local input
    evpn_runtime_identity
    evpn_package_version
    input=$(cat "$EVPN_DESIRED_FILE"
        printf 'runtime.package-version=%s\n' "$EVPN_RUNTIME_VERSION"
        printf 'runtime.build-identity=%s\n' "$EVPN_RUNTIME_BUILD_ID"
        printf 'runtime.payload-sha256=%s\n' "$EVPN_RUNTIME_PAYLOAD_SHA"
        printf 'platform.profile=%s\n' "$EVPN_PLATFORM_PROFILE"
        printf 'product.package-version=%s\n' "$EVPN_PACKAGE_VERSION")
    printf '%s\n' "$input" >"$EVPN_GENERATION_INPUT"
    EVPN_GENERATION=$(printf '%s\n' "$input" | sha256sum | awk '{print $1}')
    case "$EVPN_GENERATION" in
        [0-9a-f]*) ;;
        *) evpn_die "cannot compute configuration generation" ;;
    esac
    [ "${#EVPN_GENERATION}" -eq 64 ] || evpn_die "generation is not a SHA-256 digest"
}

# ---------------------------------------------------------------- inventory

evpn_inventory_reset() {
    evpn_atomic_write "$EVPN_INVENTORY_FILE" 0640 "" || evpn_die "cannot reset inventory"
}

evpn_inventory_add() {
    local line=$1 kind name current filtered content
    kind=${line%%|*}
    name=${line#*|}
    name=${name%%|*}
    # One record per resource: re-recording a resource must replace its
    # previous identity (a recreated namespace has a new inode), never append
    # a second, ambiguous record for the same kind and name.
    if [ -r "$EVPN_INVENTORY_FILE" ]; then
        filtered=$(awk -F'|' -v k="$kind" -v n="$name" '!($1 == k && $2 == n)' \
            "$EVPN_INVENTORY_FILE" 2>/dev/null || true)
    else
        filtered=
    fi
    if [ -n "$filtered" ]; then
        content=$(printf '%s\n%s' "$filtered" "$line")
    else
        content=$line
    fi
    evpn_atomic_write "$EVPN_INVENTORY_FILE" 0640 "$content
" || evpn_die "cannot record inventory"
}
evpn_inventory_remove() {
    local kind=$1 name=$2 current
    [ -f "$EVPN_INVENTORY_FILE" ] || return 0
    current=$(awk -F'|' -v k="$kind" -v n="$name" '!($1 == k && $2 == n)' \
        "$EVPN_INVENTORY_FILE" 2>/dev/null || true)
    evpn_atomic_write "$EVPN_INVENTORY_FILE" 0640 "${current}
" || evpn_die "cannot update inventory"
}

evpn_inventory_find() {
    local kind=$1 name=$2
    [ -r "$EVPN_INVENTORY_FILE" ] || return 1
    awk -F'|' -v k="$kind" -v n="$name" '$1 == k && $2 == n { print; found = 1; exit }
        END { if (!found) exit 1 }' "$EVPN_INVENTORY_FILE"
}

evpn_inventory_has() {
    evpn_inventory_find "$1" "$2" >/dev/null 2>&1
}

evpn_inv_field() {
    local line=$1 key=$2
    awk -F'|' -v k="$key" '{
        for (i = 3; i <= NF; i++) {
            split($i, a, "=")
            if (a[1] == k) { print substr($i, index($i, "=") + 1); exit }
        }
    }' <<<"$line"
}

# ------------------------------------------------------------- iproute2 ops

evpn_ip() {
    evpn_run_priv "$EVPN_IP" "$@"
}

evpn_ip_json() {
    evpn_ip -j "$@"
}

evpn_ns_exists() {
    [ -e "$EVPN_NETNS_DIR/$EVPN_NS" ]
}

evpn_ns_inode() {
    stat -c %i "$EVPN_NETNS_DIR/$EVPN_NS" 2>/dev/null
}

evpn_ns_owned() {
    local expected=$1 actual
    actual=$(evpn_ns_inode 2>/dev/null) || return 1
    [ -n "$actual" ] && [ "$actual" = "$expected" ]
}

evpn_link_exists() {
    evpn_ip link show dev "$1" >/dev/null 2>&1
}

evpn_link_exists_ns() {
    local ns=$1 dev=$2
    evpn_ip -n "$ns" link show dev "$dev" >/dev/null 2>&1
}

evpn_link_kind() {
    evpn_ip_json -d link show dev "$1" 2>/dev/null |
        "$EVPN_ADDR" json-link-kind 2>/dev/null
}

evpn_link_kind_ns() {
    local ns=$1 dev=$2
    evpn_ip_json -n "$ns" -d link show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" json-link-kind 2>/dev/null
}

evpn_link_ifindex() {
    evpn_ip_json -d link show dev "$1" 2>/dev/null |
        "$EVPN_ADDR" json-link-ifindex 2>/dev/null
}

evpn_link_ifindex_ns() {
    local ns=$1 dev=$2
    evpn_ip_json -n "$ns" -d link show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" json-link-ifindex 2>/dev/null
}

evpn_link_peer_index_ns() {
    local ns=$1 dev=$2
    evpn_ip_json -n "$ns" -d link show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" json-link-peer 2>/dev/null
}

evpn_link_master() {
    evpn_ip_json -d link show dev "$1" 2>/dev/null |
        "$EVPN_ADDR" json-link-master 2>/dev/null
}

evpn_link_mtu() {
    evpn_ip_json -d link show dev "$1" 2>/dev/null |
        "$EVPN_ADDR" json-link-mtu 2>/dev/null
}

evpn_link_mtu_ns() {
    local ns=$1 dev=$2
    evpn_ip_json -n "$ns" -d link show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" json-link-mtu 2>/dev/null
}

evpn_link_address_ns() {
    local ns=$1 dev=$2
    evpn_ip_json -n "$ns" -d link show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" json-link-address 2>/dev/null
}

evpn_addr_present_ns() {
    local ns=$1 dev=$2 addr=$3
    evpn_ip -n "$ns" addr show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" json-addr-present "$addr" "$dev" >/dev/null 2>&1
}

# Read one VXLAN attribute from the link JSON.  The caller compares the
# result to the desired identity; an absent or malformed attribute is an
# empty string and therefore a mismatch, never a pass.
evpn_vxlan_attr_ns() {
    local ns=$1 dev=$2 attr=$3
    evpn_ip_json -n "$ns" -d link show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" "json-vxlan-$attr" 2>/dev/null || true
}

evpn_addr_list_ns() {
    local ns=$1 dev=$2
    evpn_ip -n "$ns" -6 addr show dev "$dev" 2>/dev/null |
        "$EVPN_ADDR" json-addr-list "$dev" 2>/dev/null || true
}

evpn_addr_present_default() {
    local addr=$1
    evpn_ip -6 addr show 2>/dev/null |
        "$EVPN_ADDR" json-addr-any "$addr" >/dev/null 2>&1
}

evpn_route_dev_ns() {
    local ns=$1 addr=$2
    evpn_ip -n "$ns" -6 route get "$addr" 2>/dev/null |
        "$EVPN_ADDR" json-route-dev "$addr" 2>/dev/null || true
}

# --------------------------------------------------------------- systemd

evpn_unit_start() {
    evpn_run_priv "$EVPN_SYSTEMCTL" start "edgeos-evpn@$EVPN_INSTANCE.service"
}

evpn_unit_stop() {
    evpn_run_priv "$EVPN_SYSTEMCTL" stop "edgeos-evpn@$EVPN_INSTANCE.service"
}

evpn_unit_active() {
    evpn_run_priv "$EVPN_SYSTEMCTL" is-active --quiet \
        "edgeos-evpn@$EVPN_INSTANCE.service"
}

evpn_guard_start() {
    evpn_run_priv "$EVPN_SYSTEMCTL" start --no-block \
        "edgeos-evpn-guard@$EVPN_INSTANCE.service"
}

evpn_guard_stop() {
    evpn_run_priv "$EVPN_SYSTEMCTL" stop "edgeos-evpn-guard@$EVPN_INSTANCE.service" \
        >/dev/null 2>&1 || true
}

evpn_wait_ready() {
    local want_generation=$1 deadline=$2 i generation observed
    deadline=$(( $(date +%s) + deadline ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if [ -r "$EVPN_READY_FILE" ]; then
            generation=$(evpn_kv_get "$EVPN_READY_FILE" generation 2>/dev/null || true)
            observed=$(evpn_kv_get "$EVPN_READY_FILE" observed 2>/dev/null || true)
            if [ "$generation" = "$want_generation" ] &&
                { [ "$observed" = running ] || [ "$observed" = degraded ]; }; then
                return 0
            fi
        fi
        sleep 1
    done
    # Report what the supervisor actually published, so a timeout is
    # attributable instead of a bare "wait-ready" failure.
    if [ -r "$EVPN_READY_FILE" ]; then
        generation=$(evpn_kv_get "$EVPN_READY_FILE" generation 2>/dev/null || true)
        observed=$(evpn_kv_get "$EVPN_READY_FILE" observed 2>/dev/null || true)
        evpn_diag "readiness timeout: expected generation $want_generation; ready file has generation ${generation:-missing} observed ${observed:-missing}; unit $(evpn_unit_active && echo active || echo inactive)"
    else
        evpn_diag "readiness timeout: expected generation $want_generation; no readiness record was published; unit $(evpn_unit_active && echo active || echo inactive)"
    fi
    return 1
}

evpn_service_signal_bgpd_restart() {
    local pid start i
    pid=$(evpn_state_get supervisor_pid 2>/dev/null || true)
    start=$(evpn_state_get supervisor_start 2>/dev/null || true)
    if [ -n "$pid" ] && evpn_proc_matches "$pid" "$start"; then
        kill -USR1 "$pid" 2>/dev/null || return 1
        for i in $(seq 1 30); do
            if [ -r "$EVPN_READY_FILE" ] &&
                [ "$(evpn_kv_get "$EVPN_READY_FILE" generation 2>/dev/null || true)" = "$EVPN_GENERATION" ]; then
                return 0
            fi
            sleep 1
        done
        return 1
    fi
    return 1
}

evpn_service_start_or_reload() {
    if evpn_unit_active; then
        if [ -n "${EVPN_CONFIG_CHANGED:-0}" ] && [ "$EVPN_CONFIG_CHANGED" = 1 ]; then
            if evpn_service_signal_bgpd_restart; then
                return 0
            fi
            evpn_warn "targeted bgpd restart unavailable; restarting the EVPN instance"
            evpn_unit_stop || return 1
            sleep 1
        else
            return 0
        fi
    fi
    evpn_unit_start
}

evpn_wait_unit_stopped() {
    local deadline=$1
    deadline=$(( $(date +%s) + deadline ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        evpn_unit_active || return 0
        sleep 1
    done
    return 1
}

# --------------------------------------------------------------- logging

evpn_rotate_log() {
    local file=$1 limit=$2
    [ -f "$file" ] || return 0
    local size
    size=$(stat -c %s "$file" 2>/dev/null || echo 0)
    if [ "$size" -gt "$limit" ]; then
        mv -f "$file" "$file.1" 2>/dev/null || true
        : >"$file"
        evpn_secure_file "$file" 0640 2>/dev/null || true
    fi
}

evpn_diag() {
    local msg
    msg=$(printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*")
    printf '%s\n' "$msg" >>"$EVPN_DIAG_FILE" 2>/dev/null || true
    evpn_rotate_log "$EVPN_DIAG_FILE" "$EVPN_LOG_STOP_BYTES"
}

# ----------------------------------------------------------- canary checks

evpn_canary_capture() {
    local file=$1
    {
        printf 'default_routes:\n'
        evpn_ip -6 route show 2>/dev/null || true
        printf 'default_addrs:\n'
        evpn_ip -6 addr show 2>/dev/null || true
        printf 'static_vxlan:\n'
        evpn_ip -d link show 2>/dev/null | grep -E '^[0-9]+: vxlan[0-9]+' || true
    } >"$file"
}

evpn_canary_verify() {
    local file=$1 current=$2
    [ -r "$file" ] || return 0
    evpn_canary_capture "$current"
    cmp -s "$file" "$current"
}
