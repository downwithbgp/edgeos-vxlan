#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Core grammar, address, desired-state and generation tests for edgeos-evpn.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-core
SRC="$EVPN_TEST_SRC"

# ---------------------------------------------------------------- address helper
expect_ok "evpn-addr has valid Perl syntax" perl -c "$SRC/evpn-addr"
expect_ok "canonicalises IPv6" test "$("$SRC/evpn-addr" canon 2001:0db8::1)" = 2001:db8::1
expect_ok "accepts global VTEP /64" test "$("$SRC/evpn-addr" validate-vtep 2001:db8:10::1/64)" = 2001:db8:10::1/64
expect_fail "rejects link-local VTEP" "$SRC/evpn-addr" validate-vtep fe80::1/64
expect_fail "rejects multicast neighbor" "$SRC/evpn-addr" validate-neighbor ff02::1
expect_fail "rejects loopback neighbor" "$SRC/evpn-addr" validate-neighbor ::1
expect_fail "rejects unique-local VTEP" "$SRC/evpn-addr" validate-vtep fd00::1/64
expect_fail "rejects IPv4-mapped neighbor" "$SRC/evpn-addr" validate-neighbor ::ffff:192.0.2.1
expect_ok "matches on-link gateway" "$SRC/evpn-addr" prefix-contains 2001:db8:10::1/64 2001:db8:10::2
expect_fail "rejects off-link gateway" "$SRC/evpn-addr" prefix-contains 2001:db8:10::1/64 2001:db8:11::2
expect_ok "accepts RD" "$SRC/evpn-addr" validate-rd 65010:1
expect_ok "accepts IPv4 RD" "$SRC/evpn-addr" validate-rt 192.0.2.1:5001
expect_fail "rejects malformed RD" "$SRC/evpn-addr" validate-rd 65010
expect_fail "rejects shell-unsafe RT" "$SRC/evpn-addr" validate-rt '65010:1;reboot'
expect_ok "accepts safe interface name" "$SRC/evpn-addr" validate-ifname eth1.10
expect_fail "rejects long interface name" "$SRC/evpn-addr" validate-ifname 1234567890123456
expect_ok "parses iproute2 link JSON" bash -c \
    "printf '%s' '[{\"ifindex\":7,\"ifname\":\"x\",\"mtu\":1430,\"linkinfo\":{\"info_kind\":\"vxlan\"}}]' | '$SRC/evpn-addr' json-link-kind | grep -qx vxlan"
expect_ok "parses iproute2 address text" bash -c \
    "printf '%s\n' '    inet6 2001:db8::2/64 scope global' | '$SRC/evpn-addr' json-addr-list | grep -qx '2001:db8::2/64'"
expect_ok "matches a text iproute2 address" bash -c \
    "printf '%s\n' '    inet6 2001:db8::2/64 scope global' | '$SRC/evpn-addr' json-addr-present 2001:db8::2/64"
expect_ok "parses iproute2 route text" bash -c \
    "printf '%s\n' '2001:db8::1 from :: dev vxlan100 proto kernel src 2001:db8::2' | '$SRC/evpn-addr' json-route-dev 2001:db8::1 | grep -qx vxlan100"
expect_ok "selects the requested interface's text address" bash -c \
    "printf '%s\n' '2: eth1: <BROADCAST,UP>' '    inet6 2001:db8::1/64 scope global' '3: eth2: <BROADCAST,UP>' '    inet6 2001:db8::2/64 scope global' | '$SRC/evpn-addr' json-addr-list eth2 | grep -qx '2001:db8::2/64'"
expect_fail "does not accept another interface's text address" bash -c \
    "printf '%s\n' '2: eth1: <BROADCAST,UP>' '    inet6 2001:db8::1/64 scope global' '3: eth2: <BROADCAST,UP>' '    inet6 2001:db8::2/64 scope global' | '$SRC/evpn-addr' json-addr-present 2001:db8::2/64 eth1"
expect_fail "rejects a tentative text address" bash -c \
    "printf '%s\n' '2: eth1: <BROADCAST,UP>' '    inet6 2001:db8::1/64 scope global tentative' | '$SRC/evpn-addr' json-addr-present 2001:db8::1/64 eth1"
expect_fail "rejects a dadfailed text address" bash -c \
    "printf '%s\n' '2: eth1: <BROADCAST,UP>' '    inet6 2001:db8::1/64 scope global dadfailed' | '$SRC/evpn-addr' json-addr-present 2001:db8::1/64 eth1"
expect_fail "rejects a tentative address in the any-address check" bash -c \
    "printf '%s\n' '2: eth1: <BROADCAST,UP>' '    inet6 2001:db8::1/64 scope global tentative' | '$SRC/evpn-addr' json-addr-any 2001:db8::1/64"
expect_fail "rejects a route for a different destination" bash -c \
    "printf '%s\n' '2001:db8::9 from :: dev vxlan100 proto kernel src 2001:db8::2' | '$SRC/evpn-addr' json-route-dev 2001:db8::1"
expect_fail "rejects unreachable route text" bash -c \
    "printf '%s\n' 'unreachable 2001:db8::1 dev vxlan100' | '$SRC/evpn-addr' json-route-dev 2001:db8::1"
expect_fail "rejects route text without an output device" bash -c \
    "printf '%s\n' '2001:db8::1 from :: proto kernel src 2001:db8::2' | '$SRC/evpn-addr' json-route-dev 2001:db8::1"
expect_ok "parses a route gateway" bash -c \
    "printf '%s\n' '2001:db8::1 from :: via fe80::1 dev vxlan100 proto static' | '$SRC/evpn-addr' json-route-gateway | grep -qx 'fe80::1'"

# ---------------------------------------------------------- config fixture
setup_case() {
    local name=$1
    CASE="$EVPN_TEST_TMP/$name"
    mkdir -p "$CASE"
    make_runtime "$CASE/runtime"
    make_api "$CASE" "$CASE/db"
    make_fake_ip "$CASE"
    write_gate "$CASE/gate"
    evpn_test_env "$CASE"
}

run_config() {
    (
        # shellcheck source=../src/evpn-common.sh
        . "$SRC/evpn-common.sh"
        # shellcheck source=../src/evpn-config.sh
        . "$SRC/evpn-config.sh"
        evpn_state_init evpn0
        evpn_config_load evpn0 || exit 1
        printf 'GENERATION=%s\n' "$EVPN_GENERATION"
        cat "$EVPN_DESIRED_FILE"
    ) 2>&1
}

setup_case success
OUT=$(run_config)
expect_ok "accepts a complete instance" grep -qx 'GENERATION=[0-9a-f]*' <<<"$OUT"
expect_ok "desired state records the VTEP" grep -qx 'vtep.local=2001:db8:10::1/64' <<<"$OUT"
expect_ok "desired state records the RD" grep -qx 'vni.5001.rd=65010:1' <<<"$OUT"
expect_ok "desired state records the tenant bridge" grep -qx 'vni.5001.tenant.bridge=br5001' <<<"$OUT"
GEN1=$(awk -F= '/^GENERATION=/{print $2}' <<<"$OUT")
OUT2=$(run_config)
GEN2=$(awk -F= '/^GENERATION=/{print $2}' <<<"$OUT2")
expect_ok "generation is deterministic" test "$GEN1" = "$GEN2"

# Change the local ASN and require a new generation.
sed -i 's/^protocols evpn evpn0 bgp local-as|65010$/protocols evpn evpn0 bgp local-as|65011/' "$CASE/db"
OUT3=$(run_config)
GEN3=$(awk -F= '/^GENERATION=/{print $2}' <<<"$OUT3")
expect_ok "generation changes with desired state" test "$GEN1" != "$GEN3"

# ---------------------------------------------------------- flag nodes
setup_case flags
printf 'protocols evpn evpn0 disable|\n' >>"$CASE/db"
OUT=$(run_config)
expect_ok "disable flag is present in the committed configuration" \
    grep -qx 'disabled=1' <<<"$OUT"
expect_ok "disable flag is recorded in the canonical desired state" \
    grep -qx 'disabled=1' "$CASE/state/evpn0/desired"
sed -i '/^protocols evpn evpn0 disable|$/d' "$CASE/db"
OUT=$(run_config)
expect_ok "removing the disable flag clears the disabled state" \
    grep -qx 'disabled=0' <<<"$OUT"

printf 'protocols evpn evpn0 bgp neighbor 2001:db8:10::2 route-reflector-client|\n' >>"$CASE/db"
OUT=$(run_config)
expect_ok "route-reflector-client flag is detected" \
    grep -qx 'neighbor.2001:db8:10::2.rr-client=1' <<<"$OUT"
sed -i '/^protocols evpn evpn0 bgp neighbor 2001:db8:10::2 route-reflector-client|$/d' "$CASE/db"
OUT=$(run_config)
expect_ok "removing route-reflector-client clears the RR state" \
    grep -qx 'neighbor.2001:db8:10::2.rr-client=0' <<<"$OUT"

OUT=$( ( . "$SRC/evpn-common.sh"; . "$SRC/evpn-config.sh"; evpn_state_init evpn0; evpn_config_instance_count ) 2>&1 )
expect_ok "instance enumeration remains correct with flag nodes" grep -qx '1' <<<"$OUT"

setup_case invalid_local_as
sed -i 's/^protocols evpn evpn0 bgp local-as|65010$/protocols evpn evpn0 bgp local-as|0/' "$CASE/db"
if run_config >/dev/null 2>&1; then
    bad "rejects an out-of-range BGP local-as"
else
    ok
fi

# ---------------------------------------------------------- negative cases
expect_case_fails() {
    local name=$1 desc=$2
    setup_case "$name"
    if run_config >/dev/null 2>&1; then
        bad "$desc"
    else
        ok
    fi
}

setup_case vtep_owned
sed -i 's#2001:db8:10::a/64#2001:db8:10::1/64#' "$CASE/ip"
if run_config >/dev/null 2>&1; then bad "rejects a VTEP address owned in the default namespace"; else ok; fi

setup_case linklocal
sed -i 's#^protocols evpn evpn0 vtep local-address|.*#protocols evpn evpn0 vtep local-address|fe80::1/64#' "$CASE/db"
if run_config >/dev/null 2>&1; then bad "rejects a link-local VTEP"; else ok; fi

setup_case missing_bridge
sed -i '/^interfaces bridge br5001/d' "$CASE/db"
if run_config >/dev/null 2>&1; then bad "rejects a missing tenant bridge"; else ok; fi

setup_case bridge_mtu
sed -i 's/^interfaces bridge br5001 mtu|1430$/interfaces bridge br5001 mtu|1500/' "$CASE/db"
if run_config >/dev/null 2>&1; then bad "rejects tenant bridge MTU above VNI MTU"; else ok; fi

setup_case bad_mtu
sed -i 's/^protocols evpn evpn0 vni 5001 mtu|1430$/protocols evpn evpn0 vni 5001 mtu|1200/' "$CASE/db"
if run_config >/dev/null 2>&1; then bad "rejects an out-of-range VNI MTU"; else ok; fi

setup_case duplicate_rd
cat >>"$CASE/db" <<'EOF'
protocols evpn evpn0 vni 5002|
protocols evpn evpn0 vni 5002 mtu|1430
protocols evpn evpn0 vni 5002 route-distinguisher|65010:1
protocols evpn evpn0 vni 5002 route-target|
protocols evpn evpn0 vni 5002 route-target import|65010:5002
protocols evpn evpn0 vni 5002 route-target export|65010:5002
protocols evpn evpn0 vni 5002 tenant|
protocols evpn evpn0 vni 5002 tenant bridge|br5002
interfaces bridge br5002|
interfaces bridge br5002 mtu|1430
EOF
if run_config >/dev/null 2>&1; then bad "rejects duplicate RDs"; else ok; fi

setup_case multiple
printf 'protocols evpn evpn1|\n' >>"$CASE/db"
if run_config >/dev/null 2>&1; then bad "rejects a second EVPN instance"; else ok; fi

setup_case missing_neighbor
sed -i '/^protocols evpn evpn0 bgp neighbor/d' "$CASE/db"
if run_config >/dev/null 2>&1; then bad "rejects a missing BGP neighbor"; else ok; fi

setup_case underlay_bridge
sed -i 's/"link_type":"ether"}/"link_type":"ether","master":"br0"}/' "$CASE/ip"
if run_config >/dev/null 2>&1; then bad "rejects an underlay bridge port"; else ok; fi

# ---------------------------------------------------------- multiple VNIs
setup_case multiveni
cat >>"$CASE/db" <<'EOF'
protocols evpn evpn0 vni 5002|
protocols evpn evpn0 vni 5002 mtu|1430
protocols evpn evpn0 vni 5002 route-distinguisher|65010:2
protocols evpn evpn0 vni 5002 route-target|
protocols evpn evpn0 vni 5002 route-target import|65010:5002
protocols evpn evpn0 vni 5002 route-target export|65010:5002
protocols evpn evpn0 vni 5002 tenant|
protocols evpn evpn0 vni 5002 tenant bridge|br5002
interfaces bridge br5002|
interfaces bridge br5002 mtu|1430
EOF
OUT4=$(run_config)
expect_ok "accepts two VNIs with distinct RDs/RTs/bridges"     grep -qx 'vni.5002.rd=65010:2' <<<"$OUT4"

# ---------------------------------------------------------- runtime/prereq failures
setup_case missing_runtime
rm -f "$CASE/runtime/current"
if run_config >/dev/null 2>&1; then bad "rejects a missing FRR runtime"; else ok; fi

setup_case wrong_runtime_version
sed -i 's/^package-version=.*/package-version=10.7.1+wrong/' "$CASE/runtime/10.7.1/share/edgeos-frr-runtime.manifest"
if run_config >/dev/null 2>&1; then bad "rejects a mismatched FRR runtime version"; else ok; fi

setup_case missing_underlay
sed -i '/"-j -d link show dev eth1"/,/;;/d; /"link show dev eth1") exit 0 ;;/d' "$CASE/ip"
if run_config >/dev/null 2>&1; then bad "rejects a missing underlay interface"; else ok; fi

# ---------------------------------------------------------- bridge gate
gate_state() {
    ( . "$SRC/evpn-common.sh"; evpn_gate_state )
}

setup_case gate
expect_ok "accepts a valid schema-2 H gate marker" test "$(gate_state)" = qualified

setup_case gate_schema1
sed -i 's/^schema=2$/schema=1/' "$CASE/gate"
expect_ok "rejects schema 1" test "$(gate_state)" = invalid

setup_case gate_missing
sed -i '/^firmware-identity=/d' "$CASE/gate"
expect_ok "rejects a missing firmware identity" test "$(gate_state)" = invalid

setup_case gate_duplicate
printf 'schema=2\n' >>"$CASE/gate"
expect_ok "rejects a duplicate field" test "$(gate_state)" = invalid

setup_case gate_unknown
printf 'unknown-key=x\n' >>"$CASE/gate"
expect_ok "rejects an unknown field" test "$(gate_state)" = invalid

setup_case gate_malformed
printf 'not-a-key-value\n' >>"$CASE/gate"
expect_ok "rejects a malformed line" test "$(gate_state)" = invalid

setup_case gate_firmware
sed -i 's/^firmware-identity=.*/firmware-identity=wrong/' "$CASE/gate"
expect_ok "rejects a wrong firmware identity" test "$(gate_state)" = invalid

setup_case gate_kernel
sed -i 's/^kernel-identity=.*/kernel-identity=wrong/' "$CASE/gate"
expect_ok "rejects a wrong kernel identity" test "$(gate_state)" = invalid

setup_case gate_kernel_build
sed -i 's/^kernel-build=.*/kernel-build=wrong/' "$CASE/gate"
expect_ok "rejects a wrong kernel build" test "$(gate_state)" = invalid

setup_case gate_bridge
sed -i 's/^bridge-engine-identity=.*/bridge-engine-identity=wrong/' "$CASE/gate"
expect_ok "rejects a wrong bridge engine identity" test "$(gate_state)" = invalid

setup_case gate_config
sed -i 's/^config-engine-version=.*/config-engine-version=wrong/' "$CASE/gate"
expect_ok "rejects a wrong config engine identity" test "$(gate_state)" = invalid

setup_case gate_procedure
sed -i 's/^procedure-version=.*/procedure-version=wrong/' "$CASE/gate"
expect_ok "rejects an unsupported procedure" test "$(gate_state)" = invalid

setup_case gate_evidence_hash
sed -i 's/^evidence-sha256=.*/evidence-sha256=0000000000000000000000000000000000000000000000000000000000000000/' "$CASE/gate"
expect_ok "rejects a bad evidence digest" test "$(gate_state)" = invalid

setup_case gate_evidence_outside
printf 'outside\n' >"$CASE/outside.txt"
sed -i "s#^evidence-path=.*#evidence-path=$CASE/outside.txt#" "$CASE/gate"
expect_ok "rejects evidence outside the evidence root" test "$(gate_state)" = invalid

setup_case gate_evidence_symlink
mv "$CASE/evidence/bridge-preservation.txt" "$CASE/evidence/real.txt"
ln -s real.txt "$CASE/evidence/bridge-preservation.txt"
expect_ok "rejects a symlinked evidence file" test "$(gate_state)" = invalid

setup_case gate_mode
chmod 0666 "$CASE/gate"
expect_ok "rejects a group/world-writable record" test "$(gate_state)" = invalid

setup_case gate_symlink
mv "$CASE/gate" "$CASE/gate.real"
ln -s gate.real "$CASE/gate"
expect_ok "rejects a symlinked record" test "$(gate_state)" = invalid

setup_case gate_actions
write_gate "$CASE/gate" fail H
OUT=$("$SRC/evpn-reconcile" status evpn0 2>&1)
rc=$?
expect_ok "status remains available with an invalid gate" test "$rc" -eq 0
expect_ok "status reports the invalid gate" grep -q 'bridge_preservation=invalid' <<<"$OUT"
expect_ok "status reports the gate reason" grep -q 'bridge_preservation_detail=' <<<"$OUT"
apply_blocked() { "$SRC/evpn-reconcile" apply evpn0 >/dev/null 2>&1; }
expect_fail "apply is blocked by an invalid gate" apply_blocked
expect_ok "stop remains available with an invalid gate" "$SRC/evpn-reconcile" stop evpn0
expect_ok "delete remains available with an invalid gate" "$SRC/evpn-reconcile" delete evpn0

finish
