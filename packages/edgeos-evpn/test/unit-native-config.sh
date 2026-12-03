#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Native configuration regressions for tagged EVPN children.
#
# The API fixture models the real EdgeOS 3.0.1 contract:
#   * returnValues returns only multi-value leaf values, quoted;
#   * listNodes returns tagged child values, quoted.
# The previous fixture returned tagged children from returnValues and therefore
# concealed ENG-IPV6-23.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-native-config
SRC="$EVPN_TEST_SRC"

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

run_extract() {
    (
        . "$SRC/evpn-common.sh"
        . "$SRC/evpn-config.sh"
        evpn_state_init evpn0
        evpn_config_load evpn0 || exit 1
        printf 'NEIGHBORS=%s\n' "${NEIGHBORS[*]:-}"
        printf 'VNIS=%s\n' "${VNIS[*]:-}"
        printf 'DISABLED=%s\n' "${DESIRED_DISABLED:-0}"
        printf 'RR=%s\n' "${NEIGHBOR_RR[2001:db8:10::2]:-0}"
        cat "$EVPN_DESIRED_FILE"
    ) 2>&1
}

expect_extract_ok() {
    local name=$1 desc=$2
    setup_case "$name"
    if OUT=$(run_extract); then ok; else bad "$desc (failed: $OUT)"; fi
}

expect_current_fails() {
    local desc=$1 want=$2
    if OUT=$(run_extract); then
        bad "$desc (unexpected success)"
        return
    fi
    if grep -qF -- "$want" <<<"$OUT"; then ok; else bad "$desc (missing '$want'; got: $OUT)"; fi
}

# 1. Valid new instance with one neighbor and one VNI.
expect_extract_ok valid-one "accepts one tagged neighbor and VNI"
expect_ok "one neighbor is parsed" grep -qx 'NEIGHBORS=2001:db8:10::2' <<<"$OUT"
expect_ok "one VNI is parsed" grep -qx 'VNIS=5001' <<<"$OUT"
expect_ok "the RD is published" grep -qx 'vni.5001.rd=65010:1' <<<"$OUT"

# 2. Valid instance with multiple neighbors and VNIs.
setup_case valid-multi
cat >>"$CASE/db" <<'EOF'
protocols evpn evpn0 bgp neighbor 2001:db8:10::3|
protocols evpn evpn0 bgp neighbor 2001:db8:10::3 remote-as|65011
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
if OUT=$(run_extract); then ok; else bad "accepts multiple neighbors and VNIs (failed: $OUT)"; fi
expect_ok "the second neighbor is parsed" grep -q '2001:db8:10::3' <<<"$OUT"
expect_ok "the second VNI is parsed" grep -q '5002' <<<"$OUT"
expect_ok "the second RD is published" grep -qx 'vni.5002.rd=65010:2' <<<"$OUT"

# 3. Missing neighbor.
setup_case missing-neighbor
sed -i '/^protocols evpn evpn0 bgp neighbor/d' "$CASE/db"
expect_current_fails "rejects an enabled instance with no neighbor" \
    "at least one bgp neighbor is required"
# 4. Missing VNI.
setup_case missing-vni
sed -i '/^protocols evpn evpn0 vni/d' "$CASE/db"
expect_current_fails "rejects an enabled instance with no VNI" \
    "at least one vni is required"
# 5. Incomplete neighbor.
setup_case incomplete-neighbor
sed -i '/bgp neighbor 2001:db8:10::2 remote-as/d' "$CASE/db"
expect_current_fails "rejects an incomplete neighbor" \
    "remote-as must be 1-4294967294"
# 6. Incomplete VNI.
setup_case incomplete-vni
sed -i '/vni 5001 route-distinguisher/d' "$CASE/db"
expect_current_fails "rejects an incomplete VNI" \
    "route-distinguisher is invalid"
# 7. Invalid leaf value.
setup_case invalid-local-as
sed -i 's/^\(protocols evpn evpn0 bgp local-as\)|.*/\1|0/' "$CASE/db"
expect_current_fails "rejects an invalid local-as" \
    "bgp local-as must be 1-4294967294"
# 8. Removing the last neighbor from an enabled instance.
setup_case remove-last-neighbor
sed -i '/^protocols evpn evpn0 bgp neighbor/d' "$CASE/db"
expect_current_fails "rejects removal of the last neighbor" \
    "at least one bgp neighbor is required"
# 9. Removing the last VNI from an enabled instance.
setup_case remove-last-vni
sed -i '/^protocols evpn evpn0 vni/d' "$CASE/db"
expect_current_fails "rejects removal of the last VNI" \
    "at least one vni is required"

# 10. Administrative disable still validates the complete instance.
setup_case disable
printf 'protocols evpn evpn0 disable|\n' >>"$CASE/db"
if OUT=$(run_extract); then ok; else bad "accepts a complete disabled instance (failed: $OUT)"; fi
expect_ok "disable is published" grep -qx 'DISABLED=1' <<<"$OUT"
# 11. Re-enable after a complete configuration.
setup_case reenable
if OUT=$(run_extract); then ok; else bad "accepts a complete re-enabled instance (failed: $OUT)"; fi
expect_ok "re-enable clears the disabled state" grep -qx 'DISABLED=0' <<<"$OUT"
# 12. Configured neighbor change.
setup_case neighbor-change
sed -i 's/remote-as|65010/remote-as|65011/' "$CASE/db"
if OUT=$(run_extract); then ok; else bad "accepts a neighbor change (failed: $OUT)"; fi
expect_ok "neighbor change is published" grep -qx 'neighbor.2001:db8:10::2.remote-as=65011' <<<"$OUT"
# 13. VNI configuration change.
setup_case vni-change
sed -i 's/route-distinguisher|65010:1/route-distinguisher|65010:9/' "$CASE/db"
if OUT=$(run_extract); then ok; else bad "accepts a VNI change (failed: $OUT)"; fi
expect_ok "VNI change is published" grep -qx 'vni.5001.rd=65010:9' <<<"$OUT"
# 14. Route-reflector-client flag.
setup_case rr-client
printf 'protocols evpn evpn0 bgp neighbor 2001:db8:10::2 route-reflector-client|\n' >>"$CASE/db"
if OUT=$(run_extract); then ok; else bad "accepts the route-reflector-client flag (failed: $OUT)"; fi
expect_ok "route-reflector-client is parsed" grep -qx 'RR=1' <<<"$OUT"
expect_ok "route-reflector-client is published" grep -qx 'neighbor.2001:db8:10::2.rr-client=1' <<<"$OUT"

# 15. Complete instance deletion is not an invalid configuration.
setup_case deletion
sed -i '/^protocols evpn/d' "$CASE/db"
OUT=$( (
    . "$SRC/evpn-common.sh"
    . "$SRC/evpn-config.sh"
    evpn_state_init evpn0
    rc=0
    evpn_config_read evpn0 || rc=$?
    printf 'RC=%s\n' "$rc"
    printf 'ERRORS=%s\n' "${#CONFIG_ERRORS[@]}"
) 2>&1 )
expect_ok "deletion returns not-configured" grep -qx 'RC=1' <<<"$OUT"
expect_ok "deletion is not reported as invalid" grep -qx 'ERRORS=0' <<<"$OUT"

# 16. Unrelated administrator configuration.
setup_case unrelated
printf 'system host-name|edgeos-test\n' >>"$CASE/db"
if OUT=$(run_extract); then ok; else bad "accepts unrelated administrator configuration (failed: $OUT)"; fi
expect_ok "the EVPN instance still parses" grep -qx 'VNIS=5001' <<<"$OUT"

# 17. A rejected configuration does not replace the last known good state.
setup_case rejected-preserves
sed -i '/^protocols evpn evpn0 bgp neighbor/d' "$CASE/db"
OUT=$( (
    . "$SRC/evpn-common.sh"
    . "$SRC/evpn-config.sh"
    evpn_state_init evpn0
    mkdir -p "$(dirname "$EVPN_DESIRED_FILE")"
    printf 'last-known-good\n' >"$EVPN_DESIRED_FILE"
    rc=0
    evpn_config_load evpn0 || rc=$?
    printf 'RC=%s\n' "$rc"
    printf 'DESIRED=%s\n' "$EVPN_DESIRED_FILE"
    cat "$EVPN_DESIRED_FILE"
) 2>&1 )
expect_ok "a rejected configuration is not published" grep -qx 'RC=1' <<<"$OUT"
if grep -qx 'last-known-good' <<<"$OUT"; then
    ok
else
    bad "the last known good state is preserved (got: $OUT)"
fi

# 18. A failed native commit with partial side effects is exercised by the
# genuine-engine and qualification-recovery scenarios, not by the pure config
# fixture.  The staged/committed/saved distinction is recorded in the engine
# harness (showCfg before commit vs the committed tree after commit).

finish
