#!/bin/bash
# Phase VIII-B mutation authorization and rollback serialization.
#
# A mutation may proceed only while a live, generation-bound authorization
# exists. The authorization is written once by the controller (or the test
# harness), before any mutation. It fixes:
#   generation, restore_at (mutation hard stop), deadline (absolute), stale
#
# The watchdog writes a separate state file with its PID and the same
# generation/times. The controller heartbeat only refreshes the heartbeat file
# mtime; it cannot change the generation, restore_at, deadline or stale value.
#
# p8b_auth_require is the mutation gate. It fails closed when any part is
# missing, expired, revoked, stale or inconsistent. A successful rollback
# revokes the generation by writing status=restored and the `restored` marker;
# the same generation cannot authorize another mutation. A new experiment must
# start with a new generation and a fresh authorization.
#
# Restoration (p8b-rollback.sh --restore) never requires authorization.

P8B_AUTH_DIR=${P8B_ROLLBACK_DIR:-/root.dev/p8b-rollback}
P8B_AUTH_FILE=$P8B_AUTH_DIR/authorization
P8B_WATCHDOG_STATE=$P8B_AUTH_DIR/watchdog.state
P8B_HEARTBEAT_FILE=$P8B_AUTH_DIR/heartbeat
P8B_RESTORED_FILE=$P8B_AUTH_DIR/restored
P8B_ARMED_FILE=$P8B_AUTH_DIR/armed

p8b_auth_kv() {
    local file=$1 key=$2
    sed -n "s/^${key}=//p" "$file" 2>/dev/null | tail -1
}

p8b_auth_now() { date +%s; }

p8b_auth_token_ok() {
    case "$1" in
        ''|*[!A-Za-z0-9_.:-]*) return 1 ;;
        *) return 0 ;;
    esac
}

p8b_auth_fail() {
    printf 'AUTH_INVALID %s\n' "$*" >&2
    return 1
}

p8b_auth_write_atomic() {
    local file=$1 content=$2 tmp
    mkdir -p "$P8B_AUTH_DIR" 2>/dev/null || return 1
    chmod 700 "$P8B_AUTH_DIR" 2>/dev/null || true
    tmp=$(mktemp "$P8B_AUTH_DIR/.auth.XXXXXX") || return 1
    if ! printf '%s\n' "$content" >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    chmod 600 "$tmp" 2>/dev/null || true
    mv "$tmp" "$file"
}

p8b_auth_init() {
    local gen=$1 restore_at=$2 deadline=$3 stale=$4 now
    p8b_auth_token_ok "$gen" || { p8b_auth_fail "generation token"; return 1; }
    case "$restore_at$deadline$stale" in
        ''|*[!0-9]*) p8b_auth_fail "times must be numeric"; return 1 ;;
    esac
    now=$(p8b_auth_now)
    [ "$restore_at" -gt "$now" ] || { p8b_auth_fail "restore_at is not in the future"; return 1; }
    [ "$deadline" -gt "$restore_at" ] || { p8b_auth_fail "deadline is not after restore_at"; return 1; }
    [ "$stale" -gt 0 ] || { p8b_auth_fail "stale must be positive"; return 1; }
    p8b_auth_write_atomic "$P8B_AUTH_FILE" "generation=$gen
restore_at=$restore_at
deadline=$deadline
stale=$stale
status=active" || { p8b_auth_fail "cannot write authorization"; return 1; }
    rm -f "$P8B_RESTORED_FILE"
    p8b_auth_write_atomic "$P8B_HEARTBEAT_FILE" "generation=$gen
epoch=$now" || { p8b_auth_fail "cannot write heartbeat"; return 1; }
    return 0
}

p8b_auth_heartbeat() {
    local gen=$1 now status deadline
    p8b_auth_token_ok "$gen" || { p8b_auth_fail "generation token"; return 1; }
    [ -f "$P8B_AUTH_FILE" ] || { p8b_auth_fail "authorization missing"; return 1; }
    [ "$(p8b_auth_kv "$P8B_AUTH_FILE" generation)" = "$gen" ] \
        || { p8b_auth_fail "generation mismatch"; return 1; }
    status=$(p8b_auth_kv "$P8B_AUTH_FILE" status)
    [ "$status" = active ] || { p8b_auth_fail "authorization status=$status"; return 1; }
    now=$(p8b_auth_now)
    deadline=$(p8b_auth_kv "$P8B_AUTH_FILE" deadline)
    [ "$now" -lt "$deadline" ] || { p8b_auth_fail "absolute deadline passed"; return 1; }
    p8b_auth_write_atomic "$P8B_HEARTBEAT_FILE" "generation=$gen
epoch=$now" || { p8b_auth_fail "cannot write heartbeat"; return 1; }
    return 0
}

p8b_auth_watchdog_start() {
    local gen=$1 restore_at=$2 deadline=$3 stale=$4 now
    p8b_auth_token_ok "$gen" || { p8b_auth_fail "generation token"; return 1; }
    [ -f "$P8B_AUTH_FILE" ] || { p8b_auth_fail "authorization missing"; return 1; }
    [ "$(p8b_auth_kv "$P8B_AUTH_FILE" generation)" = "$gen" ] \
        || { p8b_auth_fail "generation mismatch"; return 1; }
    [ "$(p8b_auth_kv "$P8B_AUTH_FILE" status)" = active ] \
        || { p8b_auth_fail "authorization not active"; return 1; }
    [ "$(p8b_auth_kv "$P8B_AUTH_FILE" restore_at)" = "$restore_at" ] \
        || { p8b_auth_fail "restore_at mismatch"; return 1; }
    [ "$(p8b_auth_kv "$P8B_AUTH_FILE" deadline)" = "$deadline" ] \
        || { p8b_auth_fail "deadline mismatch"; return 1; }
    [ "$(p8b_auth_kv "$P8B_AUTH_FILE" stale)" = "$stale" ] \
        || { p8b_auth_fail "stale mismatch"; return 1; }
    now=$(p8b_auth_now)
    p8b_auth_write_atomic "$P8B_WATCHDOG_STATE" "generation=$gen
pid=$$
restore_at=$restore_at
deadline=$deadline
stale=$stale
started=$now" || { p8b_auth_fail "cannot write watchdog state"; return 1; }
    return 0
}

p8b_auth_watchdog_stop() {
    local pid=${1:-$$}
    [ -f "$P8B_WATCHDOG_STATE" ] || return 0
    if [ "$(p8b_auth_kv "$P8B_WATCHDOG_STATE" pid)" = "$pid" ]; then
        rm -f "$P8B_WATCHDOG_STATE"
    fi
    return 0
}

p8b_auth_mark_armed() {
    local gen=$1
    p8b_auth_token_ok "$gen" || { p8b_auth_fail "generation token"; return 1; }
    p8b_auth_write_atomic "$P8B_ARMED_FILE" "generation=$gen" \
        || { p8b_auth_fail "cannot write armed marker"; return 1; }
    return 0
}

p8b_auth_revoke() {
    local gen=$1 reason=${2:-restore} now auth_gen
    p8b_auth_token_ok "$gen" || { p8b_auth_fail "generation token"; return 1; }
    now=$(p8b_auth_now)
    if [ -f "$P8B_AUTH_FILE" ]; then
        auth_gen=$(p8b_auth_kv "$P8B_AUTH_FILE" generation)
        if [ "$auth_gen" = "$gen" ]; then
            p8b_auth_write_atomic "$P8B_AUTH_FILE" "generation=$gen
restore_at=$(p8b_auth_kv "$P8B_AUTH_FILE" restore_at)
deadline=$(p8b_auth_kv "$P8B_AUTH_FILE" deadline)
stale=$(p8b_auth_kv "$P8B_AUTH_FILE" stale)
status=restored" || { p8b_auth_fail "cannot mark authorization restored"; return 1; }
        fi
    fi
    p8b_auth_write_atomic "$P8B_RESTORED_FILE" "generation=$gen
epoch=$now
reason=$reason" || { p8b_auth_fail "cannot write restored marker"; return 1; }
    return 0
}

p8b_auth_status() {
    local gen=$1 now auth_gen status restore_at deadline stale
    local hb_gen hb_age ws_gen ws_pid ws_restore_at ws_deadline ws_stale rgen armed_gen
    p8b_auth_token_ok "$gen" || { printf 'INVALID generation token\n'; return 1; }
    [ -f "$P8B_AUTH_FILE" ] || { printf 'INVALID authorization missing\n'; return 1; }
    auth_gen=$(p8b_auth_kv "$P8B_AUTH_FILE" generation)
    [ "$auth_gen" = "$gen" ] || { printf 'INVALID stale generation\n'; return 1; }
    status=$(p8b_auth_kv "$P8B_AUTH_FILE" status)
    [ "$status" = active ] || { printf 'INVALID authorization status=%s\n' "$status"; return 1; }
    now=$(p8b_auth_now)
    restore_at=$(p8b_auth_kv "$P8B_AUTH_FILE" restore_at)
    deadline=$(p8b_auth_kv "$P8B_AUTH_FILE" deadline)
    stale=$(p8b_auth_kv "$P8B_AUTH_FILE" stale)
    [ "$now" -lt "$restore_at" ] || { printf 'INVALID mutation hard stop passed\n'; return 1; }
    [ "$now" -lt "$deadline" ] || { printf 'INVALID absolute deadline passed\n'; return 1; }
    if [ -f "$P8B_RESTORED_FILE" ]; then
        rgen=$(p8b_auth_kv "$P8B_RESTORED_FILE" generation)
        [ "$rgen" = "$gen" ] && { printf 'INVALID experiment already restored\n'; return 1; }
    fi
    [ -f "$P8B_ARMED_FILE" ] || { printf 'INVALID armed marker missing\n'; return 1; }
    armed_gen=$(p8b_auth_kv "$P8B_ARMED_FILE" generation)
    [ "$armed_gen" = "$gen" ] || { printf 'INVALID armed generation mismatch\n'; return 1; }
    [ -f "$P8B_WATCHDOG_STATE" ] || { printf 'INVALID watchdog state missing\n'; return 1; }
    ws_gen=$(p8b_auth_kv "$P8B_WATCHDOG_STATE" generation)
    ws_pid=$(p8b_auth_kv "$P8B_WATCHDOG_STATE" pid)
    ws_restore_at=$(p8b_auth_kv "$P8B_WATCHDOG_STATE" restore_at)
    ws_deadline=$(p8b_auth_kv "$P8B_WATCHDOG_STATE" deadline)
    ws_stale=$(p8b_auth_kv "$P8B_WATCHDOG_STATE" stale)
    [ "$ws_gen" = "$gen" ] || { printf 'INVALID watchdog generation mismatch\n'; return 1; }
    [ "$ws_restore_at" = "$restore_at" ] || { printf 'INVALID watchdog restore_at mismatch\n'; return 1; }
    [ "$ws_deadline" = "$deadline" ] || { printf 'INVALID watchdog deadline mismatch\n'; return 1; }
    [ "$ws_stale" = "$stale" ] || { printf 'INVALID watchdog stale mismatch\n'; return 1; }
    case "$ws_pid" in
        ''|*[!0-9]*) printf 'INVALID watchdog pid invalid\n'; return 1 ;;
    esac
    kill -0 "$ws_pid" 2>/dev/null || { printf 'INVALID watchdog pid not alive\n'; return 1; }
    [ -f "$P8B_HEARTBEAT_FILE" ] || { printf 'INVALID heartbeat missing\n'; return 1; }
    hb_gen=$(p8b_auth_kv "$P8B_HEARTBEAT_FILE" generation)
    [ "$hb_gen" = "$gen" ] || { printf 'INVALID heartbeat generation mismatch\n'; return 1; }
    hb_age=$(( now - $(stat -c %Y "$P8B_HEARTBEAT_FILE") ))
    [ "$hb_age" -ge 0 ] || { printf 'INVALID heartbeat timestamp in the future\n'; return 1; }
    [ "$hb_age" -lt "$stale" ] || { printf 'INVALID heartbeat stale age=%ss\n' "$hb_age"; return 1; }
    printf 'VALID generation=%s restore_at=%s deadline=%s stale=%s heartbeat_age=%s\n' \
        "$gen" "$restore_at" "$deadline" "$stale" "$hb_age"
    return 0
}

p8b_auth_require() {
    local out rc
    out=$(p8b_auth_status "$1")
    rc=$?
    if [ "$rc" -ne 0 ]; then
        printf '%s\n' "$out" >&2
        return 1
    fi
    return 0
}

p8b_auth_main() {
    local action=${1:-}
    shift || true
    case "$action" in
        init) p8b_auth_init "$@" ;;
        heartbeat) p8b_auth_heartbeat "$@" ;;
        revoke) p8b_auth_revoke "$@" ;;
        status) p8b_auth_status "$@" ;;
        require) p8b_auth_require "$@" ;;
        watchdog-start) p8b_auth_watchdog_start "$@" ;;
        watchdog-stop) p8b_auth_watchdog_stop "$@" ;;
        mark-armed) p8b_auth_mark_armed "$@" ;;
        *)
            printf 'usage: %s init|heartbeat|revoke|status|require|watchdog-start|watchdog-stop|mark-armed ...\n' "$0" >&2
            return 2
            ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    p8b_auth_main "$@"
fi
