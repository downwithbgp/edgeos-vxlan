#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Verification regression matrix for edgeos-evpn.
#
# Every case runs the actual evpn-reconcile implementation against a
# deterministic state root and an iproute2 stand-in.  Each run is bracketed
# by a snapshot of the state records and the namespace inode so a read-only
# claim is tested rather than asserted.  Set EVPN_TEST_SRC_OVERRIDE to run the
# matrix against a different product source tree (for example the frozen
# candidate-10 package payload).
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-verify
SRC=${EVPN_TEST_SRC_OVERRIDE:-$EVPN_TEST_SRC}
CASE=
RC=0
BEFORE=
GEN1=1111111111111111111111111111111111111111111111111111111111111111
GEN2=2222222222222222222222222222222222222222222222222222222222222222

cleanup() {
    :
}
trap 'cleanup; rm -rf "$EVPN_TEST_TMP"' EXIT

mac_for() {
    local seed=evpn0:2001:db8:10::1/64 hash
    hash=$(printf '%s' "$seed" | sha256sum | awk '{print $1}')
    printf '02:%s:%s:%s:%s:%s\n' \
        "${hash:0:2}" "${hash:2:2}" "${hash:4:2}" "${hash:6:2}" "${hash:8:2}"
}

write_fake_ip() {
    cat >"$CASE/bin/ip" <<'EOS'
#!/bin/bash
set -u
ns=host mode= dev=
while [ "$#" -gt 0 ]; do
    case "$1" in
        -j) shift ;;
        -d|-6) shift ;;
        -n) ns=$2; shift 2 ;;
        link) mode=link; shift ;;
        addr) mode=addr; shift ;;
        show) shift ;;
        dev) dev=$2; shift 2 ;;
        netns) mode=netns; shift ;;
        list) shift ;;
        *) shift ;;
    esac
done
line=$(awk -F'|' -v ns="$ns" -v dev="$dev" '
    $1 == ns && $2 == dev { print; found = 1; exit }
    END { if (!found) exit 1 }' "$EVPN_TEST_NET")
[ -n "$line" ] || exit 1
IFS='|' read -r _ _ kind ifindex mtu master mac link_index \
    vxlan_id vxlan_local vxlan_dstport nolearning inet6 <<<"$line"
case "$mode" in
    link)
        if [ -n "${EVPN_TEST_IP_COUNT:-}" ]; then
            count=0
            [ -r "$EVPN_TEST_IP_COUNT" ] && count=$(cat "$EVPN_TEST_IP_COUNT")
            count=$((count + 1))
            printf '%s\n' "$count" >"$EVPN_TEST_IP_COUNT"
            if [ -n "${EVPN_TEST_MUTATE_AFTER:-}" ] &&
                [ "$count" -eq "$EVPN_TEST_MUTATE_AFTER" ]; then
                printf '%s\n' "$EVPN_TEST_MUTATE_GENERATION" >"$EVPN_TEST_GENERATION_FILE"
            fi
        fi
        info=
        if [ "$kind" = vxlan ]; then
            nl=false
            [ "$nolearning" = 1 ] && nl=true
            info=",\"info_data\":{\"id\":$vxlan_id,\"local\":\"$vxlan_local\",\"dstport\":$vxlan_dstport,\"nolearning\":$nl}"
        fi
        printf '[{"ifindex":%s,"mtu":%s,"address":"%s","master":"%s","link_index":%s,"linkinfo":{"info_kind":"%s"%s}}]\n' \
            "$ifindex" "$mtu" "$mac" "$master" "${link_index:-0}" "$kind" "$info"
        ;;
    addr)
        [ -n "$inet6" ] || exit 1
        printf '2: %s: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu %s state UP\n' "$dev" "$mtu"
        printf '    link/ether %s brd ff:ff:ff:ff:ff:ff\n' "$mac"
        printf '    inet6 %s scope global\n' "$inet6"
        ;;
    netns)
        printf 'evpn0 (id: 1)\n'
        ;;
    *) exit 1 ;;
esac
EOS
    chmod +x "$CASE/bin/ip"
}

write_fake_systemctl() {
    cat >"$CASE/bin/systemctl" <<'EOS'
#!/bin/bash
case "${1:-}" in
    is-active)
        [ -e "${EVPN_TEST_UNIT_ACTIVE:?}" ] && exit 0
        exit 3
        ;;
    *) exit 0 ;;
esac
EOS
    chmod +x "$CASE/bin/systemctl"
}

write_state() {
    local desired=$1 observed=$2 phase=$3 failure=${4:-}
    cat >"$CASE/state/evpn0/state" <<EOF
instance=evpn0
schema=1
desired=$desired
observed=$observed
generation=$GEN1
phase=$phase
last_good_generation=$GEN1
namespace=evpn0
namespace_inode=$(stat -c %i "$CASE/netns/evpn0" 2>/dev/null || echo 0)
bridge_preservation=qualified
failure=$failure
EOF
}

healthy_fixture() {
    local inode mac
    inode=$(stat -c %i "$CASE/netns/evpn0")
    mac=$(mac_for)
    cat >"$CASE/state/evpn0/desired" <<EOF
schema=1
instance=evpn0
description=
disabled=0
vtep.underlay=eth1
vtep.local=2001:db8:10::1/64
vtep.gateway=
bgp.local-as=65010
bgp.router-id=10.0.0.1
neighbor.2001:db8:10::2.remote-as=65010
neighbor.2001:db8:10::2.rr-client=0
neighbor.2001:db8:10::2.description=
vni.5001.mtu=1500
vni.5001.rd=10.0.0.1:5001
vni.5001.rt-import=65010:5001
vni.5001.rt-export=65010:5001
vni.5001.tenant.bridge=br5001
EOF
    printf '%s\n' "$GEN1" >"$CASE/state/evpn0/current-generation"
    cat >"$CASE/state/evpn0/ready" <<EOF
generation=$GEN1
observed=running
bgp_peers=1
bgp_established=1
EOF
    cat >"$CASE/state/evpn0/inventory" <<EOF
namespace|evpn0|inode=$inode
device|evpn0-u|kind=macvlan|ns=evpn0|ifindex=10
address|evpn0-u|addr=2001:db8:10::1/64|ns=evpn0
device|vb5001|kind=bridge|ns=evpn0|ifindex=11
device|vxlan5001|kind=vxlan|ns=evpn0|ifindex=12
veth|e0t5001|peer=t5001|ns=evpn0|host_ifindex=14|peer_ifindex=13|master=br5001
EOF
    cat >"$CASE/net" <<EOF
host|br5001|bridge|21|1500||02:00:00:00:00:21|0|||||0
host|e0t5001|veth|14|1500|br5001|02:00:00:00:00:14|13|||||0
evpn0|evpn0-u|macvlan|10|1500||$mac|0|||||2001:db8:10::1/64
evpn0|vb5001|bridge|11|1500||02:00:00:00:00:11|0|||||0
evpn0|vxlan5001|vxlan|12|1500|vb5001|02:00:00:00:00:12|0|5001|2001:db8:10::1|4789|1|0
evpn0|t5001|veth|13|1500|vb5001|02:00:00:00:00:13|14|||||0
EOF
    write_state running running committed
    : >"$CASE/unit-active"
}

new_case() {
    CASE=$EVPN_TEST_TMP/$1
    mkdir -p "$CASE/state/evpn0" "$CASE/netns/evpn0" "$CASE/bin" \
        "$CASE/runtime/current/bin"
    : >"$CASE/state/evpn0/inventory"
    write_fake_ip
    write_fake_systemctl
    export EVPN_TEST_MODE=1
    export EVPN_STATE_ROOT=$CASE/state
    export EVPN_NETNS_DIR=$CASE/netns
    export EVPN_IP=$CASE/bin/ip
    export EVPN_SYSTEMCTL=$CASE/bin/systemctl
    export EVPN_LIBEXEC_DIR=$SRC
    export EVPN_ADDR=$SRC/evpn-addr
    export EVPN_RUNTIME_CURRENT=$CASE/runtime/current
    export EVPN_GATE_FILE=$CASE/gate
    export EVPN_MTU_LIMIT=1500
    export EVPN_TEST_NET=$CASE/net
    export EVPN_TEST_UNIT_ACTIVE=$CASE/unit-active
    export EVPN_TEST_IP_COUNT=$CASE/ip-count
    export EVPN_TEST_GENERATION_FILE=$CASE/state/evpn0/current-generation
    unset EVPN_TEST_MUTATE_AFTER EVPN_TEST_MUTATE_GENERATION
    rm -f "$CASE/ip-count"
    healthy_fixture
}

snapshot() {
    local exclude=${1:-}
    (
        cd "$CASE/state" || exit 1
        find . -type f -print0 | sort -z | while IFS= read -r -d '' file; do
            if [ -n "$exclude" ]; then
                # shellcheck disable=SC2254
                case "$file" in $exclude) continue ;; esac
            fi
            sha256sum "$file"
        done
    )
    stat -c 'namespace-inode:%i' "$CASE/netns/evpn0" 2>/dev/null || true
}

run_verify() {
    ( cd "$CASE" && bash "$SRC/evpn-reconcile" verify evpn0 ) \
        >"$CASE/out" 2>"$CASE/err"
    RC=$?
}

assert_rc() {
    local want=$1 desc=$2
    if [ "$RC" = "$want" ]; then
        ok
    else
        bad "$desc (rc=$RC want $want; out=$(tr '\n' ' ' <"$CASE/out"); err=$(tr '\n' ' ' <"$CASE/err"))"
    fi
}

assert_out() {
    if grep -qF -- "$1" "$CASE/out"; then
        ok
    else
        bad "$2 (missing '$1'; out=$(tr '\n' ' ' <"$CASE/out"))"
    fi
}

assert_err() {
    if grep -qF -- "$1" "$CASE/err"; then
        ok
    else
        bad "$2 (missing '$1'; err=$(tr '\n' ' ' <"$CASE/err"))"
    fi
}

assert_unchanged() {
    local desc=$1 exclude=${2:-} after
    after=$(snapshot "$exclude")
    if [ "$BEFORE" = "$after" ]; then
        ok
    else
        bad "$desc (state or namespace identity changed)"
    fi
}

# 1. Healthy configured instance.
new_case healthy
BEFORE=$(snapshot)
run_verify
assert_rc 0 "healthy instance verifies"
assert_out "observed=running" "healthy instance reports running"
assert_unchanged "healthy verification is read-only"

# 2. Unconfigured instance.
new_case unconfigured
rm -rf "$CASE/state/evpn0" "$CASE/netns/evpn0"
rm -f "$CASE/unit-active"
BEFORE=$(snapshot)
run_verify
assert_rc 0 "unconfigured instance verifies"
assert_out "observed=absent" "unconfigured instance reports absent"
assert_unchanged "unconfigured verification is read-only"
# A manually started unit with no state/desired/runtime is inconsistent.
: >"$CASE/unit-active"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "an active unit with an unconfigured instance fails"
assert_err "reason=absent-instance-unit-active" \
    "active-unit absent instance reason is identified"
assert_unchanged "active-unit absent verification is read-only"

# 3. Administratively disabled instance.
new_case disabled
sed -i 's/^disabled=0$/disabled=1/' "$CASE/state/evpn0/desired"
write_state disabled disabled committed
rm -rf "$CASE/netns/evpn0"
: >"$CASE/state/evpn0/inventory"
rm -f "$CASE/unit-active"
BEFORE=$(snapshot)
run_verify
assert_rc 0 "disabled instance verifies"
assert_out "observed=disabled" "disabled instance reports disabled"
assert_unchanged "disabled verification is read-only"
# A manually started unit on a disabled instance is inconsistent.
: >"$CASE/unit-active"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "an active unit on a disabled instance fails"
assert_err "reason=disabled-instance-unit-active" \
    "active-unit disabled instance reason is identified"
assert_unchanged "active-unit disabled verification is read-only"

# 4. Configured but stopped instance.
new_case stopped
write_state running stopped stopped
rm -f "$CASE/unit-active"
BEFORE=$(snapshot)
run_verify
assert_rc 0 "stopped instance verifies"
assert_out "observed=stopped" "stopped instance reports stopped"
assert_unchanged "stopped verification is read-only"

# 5. Guard-stopped (quiesced) instance.
new_case guard-stopped
write_state running failed quiesced "quiesced: guard stop"
rm -f "$CASE/unit-active"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "guard-stopped instance is reported as degraded"
assert_err "observed=degraded" "guard-stopped instance reports degraded"
assert_err "reason=guard-quiesced" "guard-stopped reason is identified"
assert_unchanged "guard-stopped verification is read-only"

# 6. Missing desired-state record.
new_case missing-desired
rm -f "$CASE/state/evpn0/desired"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "missing desired state fails"
assert_err "reason=desired-state-unreadable" "missing desired state reason is identified"
assert_unchanged "missing-desired verification is read-only"

# 7. Missing generation record.
new_case missing-generation
rm -f "$CASE/state/evpn0/current-generation"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "missing generation record fails"
assert_err "reason=generation-record-missing" "missing generation reason is identified"
assert_unchanged "missing-generation verification is read-only"

# 8. Mismatched generation identity.
new_case mismatched-generation
printf '%s\n' "$GEN2" >"$CASE/state/evpn0/current-generation"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "mismatched generation identity fails"
assert_err "reason=generation-identity-mismatch" "generation mismatch reason is identified"
assert_unchanged "mismatched-generation verification is read-only"

# 8b. Ready-generation identity mismatch.
new_case ready-generation-mismatch
sed -i "s/^generation=$GEN1$/generation=$GEN2/" \
    "$CASE/state/evpn0/ready"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "ready-generation mismatch fails"
assert_err "reason=ready-generation-mismatch" \
    "ready-generation mismatch reason is identified"
assert_unchanged "ready-generation verification is read-only"

# 9. Malformed or incomplete desired state.
new_case malformed-desired
sed -i '/^bgp.local-as=/d' "$CASE/state/evpn0/desired"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "malformed desired state fails"
assert_err "reason=desired-state-invalid" "malformed desired state reason is identified"
assert_unchanged "malformed-desired verification is read-only"

# 9b. A desired record with no VNI must fail rather than pass vacuously.
new_case no-vni
sed -i '/^vni\./d' "$CASE/state/evpn0/desired"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "desired state with no VNI fails"
assert_err "reason=desired-state-has-no-vni" "zero-VNI reason is identified"
assert_unchanged "zero-VNI verification is read-only"

# 10. Missing owned namespace.
new_case missing-namespace
rm -rf "$CASE/netns/evpn0"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "missing owned namespace fails"
assert_err "reason=owned-resource-mismatch" "missing namespace reason is identified"
assert_unchanged "missing-namespace verification is read-only"

# 11. Missing expected interface.
new_case missing-interface
sed -i '/^evpn0|vxlan5001|/d' "$CASE/net"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "missing expected interface fails"
assert_err "reason=owned-resource-mismatch" "missing interface reason is identified"
assert_unchanged "missing-interface verification is read-only"

# 12. Incorrect interface attributes.
new_case bad-attribute
sed -i 's/|5001|2001:db8:10::1|4789|1|/|5002|2001:db8:10::1|4789|1|/' "$CASE/net"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "incorrect VXLAN VNI fails"
assert_err "reason=owned-resource-mismatch" "incorrect attribute reason is identified"
assert_unchanged "bad-attribute verification is read-only"

# 12b. Strict attribute checks: MAC, MTU, local, dstport, learning.
strict_attr_case() {
    local name=$1 expr=$2 desc=$3
    new_case "$name"
    sed -i "$expr" "$CASE/net"
    BEFORE=$(snapshot)
    run_verify
    assert_rc 1 "$desc fails"
    assert_err "reason=owned-resource-mismatch" "$desc reason is identified"
    assert_unchanged "$desc verification is read-only"
}
strict_attr_case strict-mac \
    's/^evpn0|evpn0-u|macvlan|10|1500||[^|]*|/evpn0|evpn0-u|macvlan|10|1500||02:00:00:00:00:99|/' \
    "incorrect macvlan MAC"
strict_attr_case strict-bridge-mtu \
    's/^evpn0|vb5001|bridge|11|1500|/evpn0|vb5001|bridge|11|1400|/' \
    "incorrect bridge MTU"
strict_attr_case strict-vxlan-mtu \
    's/^evpn0|vxlan5001|vxlan|12|1500|/evpn0|vxlan5001|vxlan|12|1400|/' \
    "incorrect VXLAN MTU"
strict_attr_case strict-local \
    's/|5001|2001:db8:10::1|4789|1|/|5001|2001:db8:10::9|4789|1|/' \
    "incorrect VXLAN local"
strict_attr_case strict-dstport \
    's/|5001|2001:db8:10::1|4789|1|/|5001|2001:db8:10::1|4788|1|/' \
    "incorrect VXLAN dstport"
strict_attr_case strict-learning \
    's/|5001|2001:db8:10::1|4789|1|/|5001|2001:db8:10::1|4789|0|/' \
    "learning enabled on the VXLAN"

# 13. Foreign resource occupying an expected identity.
new_case foreign
# The namespace directory keeps its inode; the ownership record no longer
# matches it, which models a foreign namespace under the expected name.
sed -i 's/^namespace|evpn0|inode=.*/namespace|evpn0|inode=999999/' \
    "$CASE/state/evpn0/inventory"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "foreign namespace identity fails"
assert_err "reason=owned-identity-mismatch" "foreign namespace reason is identified"
assert_unchanged "foreign-namespace verification is read-only"
# The same case also checks a replaced device (ifindex changes, name does not).
inode=$(stat -c %i "$CASE/netns/evpn0")
sed -i "s/^namespace|evpn0|inode=.*/namespace|evpn0|inode=$inode/" \
    "$CASE/state/evpn0/inventory"
sed -i 's/^evpn0|vxlan5001|vxlan|12|/evpn0|vxlan5001|vxlan|99|/' "$CASE/net"
BEFORE=$(snapshot)
run_verify
assert_rc 1 "foreign device identity fails"
assert_err "reason=owned-identity-mismatch" "foreign device reason is identified"
assert_unchanged "foreign-device verification is read-only"

# 14. Concurrent lifecycle transition.
new_case concurrent
export EVPN_TEST_MUTATE_AFTER=3
export EVPN_TEST_MUTATE_GENERATION=$GEN2
BEFORE=$(snapshot './evpn0/current-generation')
run_verify
assert_rc 1 "concurrent generation change fails"
assert_err "observed=changed" "concurrent change is reported"
assert_err "reason=generation-changed-during-verify" "concurrent change reason is identified"
assert_unchanged "concurrent verification does not mutate product state" \
    './evpn0/current-generation'
unset EVPN_TEST_MUTATE_AFTER EVPN_TEST_MUTATE_GENERATION

# 15. Deleted instance with stale runtime records.
new_case deleted-stale
write_state absent absent committed
BEFORE=$(snapshot)
run_verify
assert_rc 1 "deleted instance with stale runtime fails"
assert_err "observed=stale" "stale deleted runtime is reported"
assert_err "reason=deleted-owned-runtime-present" "stale runtime reason is identified"
assert_unchanged "stale-runtime verification is read-only"

# 16. Repeated verification of unchanged healthy state.
new_case repeated
BEFORE=$(snapshot)
run_verify
assert_rc 0 "first repeated verification succeeds"
assert_out "observed=running" "first repeated verification reports running"
assert_unchanged "first repeated verification is read-only"
BEFORE=$(snapshot)
run_verify
assert_rc 0 "second repeated verification succeeds"
assert_out "observed=running" "second repeated verification reports running"
assert_unchanged "second repeated verification is read-only"

# 17. The target iproute2 VXLAN JSON spelling and the alternate spelling are
# both accepted.  The target (EdgeOS 3.0.1 iproute2 v4.14.x) emits
# local6/port/learning; local/dstport/nolearning are the alternate spelling.
check_attr() {
    local json=$1 query=$2 want=$3 desc=$4 got
    got=$(printf '%s' "$json" | "$EVPN_ADDR" "$query" 2>/dev/null)
    if [ "$got" = "$want" ]; then
        ok
    else
        bad "$desc (got '$got' want '$want')"
    fi
}
target_json='[{"linkinfo":{"info_kind":"vxlan","info_data":{"id":5001,"local6":"2001:db8:10::1","port":4789,"learning":false}}}]'
alternate_json='[{"linkinfo":{"info_kind":"vxlan","info_data":{"id":5001,"local":"2001:db8:10::1","dstport":4789,"nolearning":true}}}]'
check_attr "$target_json" json-vxlan-local 2001:db8:10::1 \
    "target local6 is accepted"
check_attr "$target_json" json-vxlan-dstport 4789 \
    "target port is accepted"
check_attr "$target_json" json-vxlan-nolearning 1 \
    "target learning=false is accepted"
check_attr "$alternate_json" json-vxlan-local 2001:db8:10::1 \
    "alternate local is accepted"
check_attr "$alternate_json" json-vxlan-dstport 4789 \
    "alternate dstport is accepted"
check_attr "$alternate_json" json-vxlan-nolearning 1 \
    "alternate nolearning is accepted"
target_learning='[{"linkinfo":{"info_kind":"vxlan","info_data":{"id":5001,"local6":"2001:db8:10::1","port":4789,"learning":true}}}]'
check_attr "$target_learning" json-vxlan-nolearning 0 \
    "target learning=true is rejected"

finish
