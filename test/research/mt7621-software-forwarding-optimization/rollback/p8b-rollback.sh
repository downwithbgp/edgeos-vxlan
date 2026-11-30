#!/bin/bash
# Device-local Phase VIII-B runtime restoration.
#
# Modes:
#   --verify   compare every recorded value with the live value; no writes
#   --restore  write every mutable value back to the snapshot and verify
#   --status   print the last result, watchdog state and runtime identities
#   --get      print one live value (type key)
#
# Restoration uses only sysfs/procfs. It never enters the EdgeOS configuration
# system, never calls `commit` or `save`, never reloads a module and never
# reboots. The snapshot is written by p8b-snapshot.sh before any mutation.
#
# Restoration is always permitted, including after the mutation authorization
# has expired. A successful restore revokes the active experiment generation
# (status=restored plus the `restored` marker), so the same generation cannot
# authorize another mutation. The watchdog invokes this script when the
# controller heartbeat is stale or at the mutation hard stop.

set -u
umask 077

DIR=${P8B_ROLLBACK_DIR:-/root.dev/p8b-rollback}
SNAP=$DIR/original-values.txt
LOG=$DIR/rollback.log
RESULT=$DIR/result
LOCK=$DIR/rollback.lock
VERIFY_ALL=$DIR/verify-all.log
MODE=${1:---restore}
ATTEMPTS=${P8B_RESTORE_ATTEMPTS:-3}
RETRY_DELAY=${P8B_RETRY_DELAY:-1}

mkdir -p "$DIR" 2>/dev/null || true
chmod 700 "$DIR" 2>/dev/null || true

log() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$LOG"; }

[ -r "$DIR/p8b-lib.sh" ] || {
    log "missing $DIR/p8b-lib.sh"
    printf 'LIB_MISSING\n' >"$RESULT"
    exit 1
}
# shellcheck disable=SC1091
# shellcheck source=p8b-lib.sh
. "$DIR/p8b-lib.sh"

[ -r "$DIR/p8b-auth.sh" ] || {
    log "missing $DIR/p8b-auth.sh"
    printf 'AUTH_LIB_MISSING\n' >"$RESULT"
    exit 1
}
# shellcheck disable=SC1091
# shellcheck source=p8b-auth.sh
. "$DIR/p8b-auth.sh"

[ -r "$SNAP" ] || {
    log "snapshot missing: $SNAP"
    printf 'SNAPSHOT_MISSING\n' >"$RESULT"
    exit 1
}

snapshot_value() {
    local type=$1 key=$2
    awk -F'\t' -v t="$type" -v k="$key" \
        '$1==t && $2==k {print $3; found=1} END {exit !found}' "$SNAP"
}

verify_loop() {
    local mode=$1 type key value current rc=0
    while IFS=$'\t' read -r type key value; do
        [ -n "${type:-}" ] || continue
        case "$type" in \#*) continue ;; esac
        if [ "$mode" = mutable ] && ! p8b_mutable "$type"; then
            continue
        fi
        current=$(p8b_current "$type" "$key")
        if [ "$current" != "$value" ]; then
            printf 'MISMATCH\t%s\t%s\texpected=%s\tactual=%s\n' \
                "$type" "$key" "$value" "$current"
            rc=1
        fi
    done <"$SNAP"
    return "$rc"
}

verify_core() {
    local type key expected current rc=0 types
    types="config_sha256 hw_nat"
    if [ "$P8B_TEST_MODE" != "1" ]; then
        types="$types offload_hwnat offload_ipsec"
    fi
    for type in $types; do
        case "$type" in
            config_sha256) key=/config/config.boot ;;
            hw_nat) key=/proc/mt7621/hw_nat ;;
            *) key=module ;;
        esac
        expected=$(snapshot_value "$type" "$key")
        current=$(p8b_current "$type" "$key")
        if [ "$current" != "$expected" ]; then
            printf 'CORE_MISMATCH\t%s\t%s\texpected=%s\tactual=%s\n' \
                "$type" "$key" "$expected" "$current"
            rc=1
        fi
    done
    return "$rc"
}

do_verify() {
    local out rc
    out=$(verify_loop all)
    rc=$?
    if [ -n "$out" ]; then
        printf '%s\n' "$out"
    fi
    if [ "$rc" -eq 0 ]; then
        printf 'VERIFY_OK\n' >"$RESULT"
        log "verify ok"
    else
        printf 'VERIFY_MISMATCH\n' >"$RESULT"
        log "verify mismatch: $(printf '%s' "$out" | tr '\n' '|')"
    fi
    return "$rc"
}

restore_irq_effective() {
    local irq=18 orig_smp orig_eff cur_eff
    orig_smp=$(snapshot_value irq_smp "$irq")
    orig_eff=$(snapshot_value irq_effective "$irq")
    [ -n "$orig_smp" ] && [ -n "$orig_eff" ] || return 0
    cur_eff=$(p8b_current irq_effective "$irq")
    [ "$cur_eff" = "$orig_eff" ] && return 0
    log "irq $irq effective=$cur_eff, forcing original effective=$orig_eff then smp=$orig_smp"
    p8b_write irq_smp "$irq" "$orig_eff" 2>/dev/null || true
    sleep 1
    p8b_write irq_smp "$irq" "$orig_smp" 2>/dev/null || true
    sleep 1
    cur_eff=$(p8b_current irq_effective "$irq")
    [ "$cur_eff" = "$orig_eff" ]
}

revoke_generation() {
    local gen=${P8B_GENERATION:-}
    [ -n "$gen" ] || gen=$(p8b_auth_kv "$P8B_AUTH_FILE" generation)
    [ -n "$gen" ] || gen=unknown
    if ! p8b_auth_revoke "$gen" restore; then
        log "restore wrote values but authorization revoke failed generation=$gen"
        return 1
    fi
    log "authorization revoked generation=$gen"
    return 0
}

do_restore() {
    local type key value current attempt ok
    local mutable_fail=0 core_fail=0 verify_rc all_rc config_now config_orig
    exec 9>"$LOCK"
    if ! flock -n 9; then
        log "another restore is running; exiting"
        printf 'BUSY\n' >"$RESULT"
        return 1
    fi
    log "restore start"
    while IFS=$'\t' read -r type key value; do
        [ -n "${type:-}" ] || continue
        case "$type" in \#*) continue ;; esac
        p8b_mutable "$type" || continue
        ok=0
        attempt=1
        while [ "$attempt" -le "$ATTEMPTS" ]; do
            if p8b_write "$type" "$key" "$value" 2>/dev/null; then
                current=$(p8b_current "$type" "$key")
                if [ "$current" = "$value" ]; then
                    ok=1
                    break
                fi
            fi
            attempt=$((attempt + 1))
            [ "$attempt" -le "$ATTEMPTS" ] && sleep "$RETRY_DELAY"
        done
        if [ "$ok" -ne 1 ]; then
            mutable_fail=1
            log "restore failed type=$type key=$key expected=$value actual=$(p8b_current "$type" "$key")"
        fi
    done <"$SNAP"

    if ! restore_irq_effective; then
        mutable_fail=1
        log "IRQ effective-affinity restore did not reach the snapshot value"
    fi

    verify_loop mutable >"$DIR/verify-mutable.log"
    verify_rc=$?
    verify_loop all >"$VERIFY_ALL"
    all_rc=$?
    if ! verify_core >>"$VERIFY_ALL"; then
        core_fail=1
    fi

    config_orig=$(snapshot_value config_sha256 /config/config.boot)
    config_now=$(p8b_current config_sha256 /config/config.boot)
    if ! revoke_generation; then
        log "restore attempted but authorization revoke failed"
        printf 'AUTH_REVOKE_FAILED\n' >"$RESULT"
        return 1
    fi
    if [ "$mutable_fail" -ne 0 ] || [ "$verify_rc" -ne 0 ]; then
        log "restore FAILED; generation revoked"
        printf 'FAIL\n' >"$RESULT"
        return 1
    fi
    if [ "$core_fail" -ne 0 ] || [ "$config_now" != "$config_orig" ]; then
        log "restore wrote values but core state changed config=$config_now/$config_orig; generation revoked"
        printf 'CORE_STATE_CHANGED\n' >"$RESULT"
        return 2
    fi
    if [ "$all_rc" -ne 0 ]; then
        log "restore ok with production drift: $(tr '\n' '|' <"$VERIFY_ALL")"
        printf 'OK_PRODUCTION_DRIFT\n' >"$RESULT"
        return 0
    fi
    log "restore ok; all values verified; generation revoked"
    printf 'OK\n' >"$RESULT"
    return 0
}

do_status() {
    local age=missing auth=disabled
    [ -f "$DIR/heartbeat" ] && age=$(( $(date +%s) - $(stat -c %Y "$DIR/heartbeat") ))
    if [ -n "${P8B_GENERATION:-}" ]; then
        auth=$(p8b_auth_status "$P8B_GENERATION" 2>&1 | head -1)
    fi
    printf 'result=%s\n' "$(cat "$RESULT" 2>/dev/null || printf unknown)"
    printf 'armed=%s\n' "$([ -f "$DIR/armed" ] && printf yes || printf no)"
    printf 'heartbeat_age_s=%s\n' "$age"
    printf 'watchdog_pid=%s\n' "$(cat "$DIR/watchdog.pid" 2>/dev/null || printf none)"
    printf 'auth=%s\n' "$auth"
    printf 'config_boot=%s\n' "$(p8b_current config_sha256 /config/config.boot)"
    printf 'hw_nat=%s\n' "$(p8b_current hw_nat /proc/mt7621/hw_nat)"
    printf 'hwnat_loaded=%s\n' "$(p8b_current offload_hwnat module)"
    printf 'ipsec_loaded=%s\n' "$(p8b_current offload_ipsec module)"
    printf 'snapshot=%s\n' "$SNAP"
    printf '%s\n' '--- last log ---'
    tail -n 8 "$LOG" 2>/dev/null || true
}

case "$MODE" in
    --verify) do_verify ;;
    --restore) do_restore ;;
    --status) do_status ;;
    --get)
        [ "$#" -eq 3 ] || {
            printf 'usage: %s --get <type> <key>\n' "$0" >&2
            exit 2
        }
        p8b_current "$2" "$3"
        ;;
    *)
        printf 'usage: %s --verify|--restore|--status|--get <type> <key>\n' "$0" >&2
        exit 2
        ;;
esac
