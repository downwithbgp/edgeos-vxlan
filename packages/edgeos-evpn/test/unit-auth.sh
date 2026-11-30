#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Authorization, state-file and inventory ownership tests.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-auth
SRC="$EVPN_TEST_SRC"

CASE="$EVPN_TEST_TMP/auth"
mkdir -p "$CASE"
make_runtime "$CASE/runtime"
make_api "$CASE" "$CASE/db"
make_fake_ip "$CASE"
write_gate "$CASE/gate"
evpn_test_env "$CASE"

# shellcheck source=../src/evpn-common.sh
. "$SRC/evpn-common.sh"
evpn_state_init evpn0
evpn_secure_dir "$EVPN_INSTANCE_DIR" 0750
evpn_lock_acquire

sleep 300 &
WATCHDOG_PID=$!
WATCHDOG_ID=$(evpn_proc_identity "$WATCHDOG_PID")
trap 'kill "$WATCHDOG_PID" 2>/dev/null || true; rm -rf "$EVPN_TEST_TMP"' EXIT

GEN=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
NOW=$(date +%s)
EVPN_GENERATION=$GEN
EVPN_OPERATION=unit
cat >"$EVPN_AUTH_FILE" <<EOF
instance=evpn0
operation=unit
generation=$GEN
created_at=$NOW
mutation_hard_stop=$((NOW + 120))
deadline=$((NOW + 60))
stale_interval=60
owner_pid=$$
owner_start=$(evpn_proc_identity $$)
watchdog_pid=$WATCHDOG_PID
watchdog_start=$WATCHDOG_ID
status=active
EOF
chmod 0640 "$EVPN_AUTH_FILE"
printf '%s\n' "$GEN" >"$EVPN_HEARTBEAT_FILE"
chmod 0640 "$EVPN_HEARTBEAT_FILE"

auth_once() { ( evpn_auth_require ); }

expect_ok "valid authorization passes" auth_once

EVPN_GENERATION=ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
expect_fail "wrong generation is refused" auth_once
EVPN_GENERATION=$GEN

sed -i "s/^deadline=.*/deadline=$((NOW - 1))/" "$EVPN_AUTH_FILE"
expect_fail "expired deadline is refused" auth_once
sed -i "s/^deadline=.*/deadline=$((NOW + 60))/" "$EVPN_AUTH_FILE"

sed -i "s/^mutation_hard_stop=.*/mutation_hard_stop=$((NOW - 1))/" "$EVPN_AUTH_FILE"
expect_fail "expired hard stop is refused" auth_once
sed -i "s/^mutation_hard_stop=.*/mutation_hard_stop=$((NOW + 120))/" "$EVPN_AUTH_FILE"

touch -d "@$((NOW - 120))" "$EVPN_HEARTBEAT_FILE"
expect_fail "stale heartbeat is refused" auth_once
printf '%s\n' "$GEN" >"$EVPN_HEARTBEAT_FILE"

printf '%s\n' ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff >"$EVPN_HEARTBEAT_FILE"
expect_fail "heartbeat generation mismatch is refused" auth_once
printf '%s\n' "$GEN" >"$EVPN_HEARTBEAT_FILE"

kill "$WATCHDOG_PID" 2>/dev/null || true
wait "$WATCHDOG_PID" 2>/dev/null || true
expect_fail "dead watchdog is refused" auth_once
sleep 300 &
WATCHDOG_PID=$!
WATCHDOG_ID=$(evpn_proc_identity "$WATCHDOG_PID")
sed -i "s/^watchdog_pid=.*/watchdog_pid=$WATCHDOG_PID/; s/^watchdog_start=.*/watchdog_start=$WATCHDOG_ID/" "$EVPN_AUTH_FILE"
expect_ok "restored independent watchdog passes" auth_once

sed -i 's/^status=active$/status=revoked/' "$EVPN_AUTH_FILE"
expect_fail "revoked authorization is refused" auth_once
sed -i 's/^status=revoked$/status=active/' "$EVPN_AUTH_FILE"

expect_ok "ownership inventory records a device" bash -c \
    ". '$SRC/evpn-common.sh'; evpn_state_init evpn0; evpn_inventory_reset; evpn_inventory_add 'device|a|kind=vxlan'; evpn_inventory_add 'device|ab|kind=vxlan'; evpn_inventory_remove device a; evpn_inventory_has device ab && ! evpn_inventory_has device a"

expect_ok "inventory removal is exact, not substring" bash -c \
    ". '$SRC/evpn-common.sh'; evpn_state_init evpn0; evpn_inventory_reset; evpn_inventory_add 'device|vxlan5001|kind=vxlan'; evpn_inventory_remove device vxlan500; evpn_inventory_has device vxlan5001"

expect_ok "atomic state file has the requested mode" bash -c \
    ". '$SRC/evpn-common.sh'; evpn_state_init evpn0; evpn_secure_dir \"\$EVPN_INSTANCE_DIR\" 0750; evpn_atomic_write \"\$EVPN_STATE_FILE\" 0640 'a=b'; [ \"\$(stat -c %a \"\$EVPN_STATE_FILE\")\" = 640 ]"

expect_ok "key/value update preserves other fields" bash -c \
    ". '$SRC/evpn-common.sh'; evpn_state_init evpn0; evpn_atomic_write \"\$EVPN_STATE_FILE\" 0640 'a=1
b=2
'; evpn_kv_set \"\$EVPN_STATE_FILE\" b 3 0640; [ \"\$(evpn_kv_get \"\$EVPN_STATE_FILE\" a)\" = 1 ] && [ \"\$(evpn_kv_get \"\$EVPN_STATE_FILE\" b)\" = 3 ]"

EVPN_LOCK_HELD=0
expect_fail "authorization without the instance lock is refused" auth_once
EVPN_LOCK_HELD=1

finish
