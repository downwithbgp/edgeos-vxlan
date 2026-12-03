#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Operational lifecycle-state matrix for edgeos-evpn.
#
# The active configuration comes from the session-independent showConfig API;
# runtime state is a fallback only when that API is unavailable.  A stopped,
# degraded or disabled configured instance must never be reported as never
# configured.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-op-lifecycle
SRC="$EVPN_TEST_SRC"
CASE=

cleanup() {
    :
}
trap 'cleanup; rm -rf "$EVPN_TEST_TMP"' EXIT

setup_case() {
    local name=$1
    CASE="$EVPN_TEST_TMP/$name"
    mkdir -p "$CASE/state/evpn0" "$CASE/netns" "$CASE/bin" \
        "$CASE/runtime/current/bin" "$CASE/evidence"
    : >"$CASE/config"
    : >"$CASE/netns/evpn0"
    : >"$CASE/systemctl.log"
    : >"$CASE/vtysh.log"
    : >"$CASE/state/evpn0/desired"
    : >"$CASE/state/evpn0/diagnostics"
    : >"$CASE/state/evpn0/ready"
    : >"$CASE/state/evpn0/daemons"

    cat >"$CASE/bin/op-api" <<'EOS'
#!/bin/bash
if [ "${EVPN_TEST_OP_FAIL:-0}" = 1 ]; then
    echo "active configuration unavailable" >&2
    exit 2
fi
if [ -s "${EVPN_TEST_OP_CONFIG:?}" ]; then
    echo 'set evpn0'
fi
exit 0
EOS
    cat >"$CASE/bin/ip" <<'EOS'
#!/bin/bash
case "${1:-}" in
    netns)
        shift
        if [ "${1:-}" = exec ]; then
            shift
            [ "$#" -gt 0 ] && shift
            exec "$@"
        fi
        exit 0
        ;;
    *) exit 0 ;;
esac
EOS
    cat >"$CASE/bin/systemctl" <<'EOS'
#!/bin/bash
printf '%s\n' "$*" >>"${EVPN_TEST_SYSTEMCTL_LOG:?}"
case "${1:-}" in
    is-active) [ -e "${EVPN_TEST_STOPPED:?}" ] && exit 3; exit 0 ;;
    stop) : >"${EVPN_TEST_STOPPED:?}"; exit 0 ;;
    *) exit 0 ;;
esac
EOS
    cat >"$CASE/runtime/current/bin/vtysh" <<'EOS'
#!/bin/bash
cmd=
while [ "$#" -gt 0 ]; do
    if [ "$1" = -c ]; then cmd=$2; shift; fi
    shift
done
printf '%s\n' "$cmd" >>"${EVPN_TEST_VTYSH_LOG:?}"
case "$cmd" in
    'show evpn vni') echo 'VNI 5101 bridge vb5101' ;;
    'show evpn vni 5101') echo 'VNI 5101 bridge vb5101' ;;
    'show evpn mac vni 5101') echo 'MAC 00:11:22:33:44:55' ;;
    'show evpn mac vni all') echo 'MAC all' ;;
    'show bgp l2vpn evpn summary') echo 'BGP EVPN summary: 1 established' ;;
    'show bgp l2vpn evpn') echo 'BGP EVPN routes' ;;
    *) echo "unexpected vtysh command: $cmd" >&2; exit 1 ;;
esac
EOS
    chmod +x "$CASE/bin/op-api" "$CASE/bin/ip" "$CASE/bin/systemctl" \
        "$CASE/runtime/current/bin/vtysh"
    write_gate "$CASE/gate"

    export EVPN_TEST_MODE=1
    export PATH="$CASE/bin:$PATH"
    export EVPN_STATE_ROOT="$CASE/state"
    export EVPN_NETNS_DIR="$CASE/netns"
    export EVPN_IP="$CASE/bin/ip"
    export EVPN_SYSTEMCTL="$CASE/bin/systemctl"
    export EVPN_OP_API="$CASE/bin/op-api"
    export EVPN_TEST_OP_CONFIG="$CASE/config"
    export EVPN_TEST_OP_FAIL=0
    export EVPN_LIBEXEC_DIR="$SRC"
    export EVPN_SBIN_DIR="$SRC"
    export EVPN_RUNTIME_CURRENT="$CASE/runtime/current"
    export EVPN_TEST_SYSTEMCTL_LOG="$CASE/systemctl.log"
    export EVPN_TEST_STOPPED="$CASE/stopped"
    export EVPN_TEST_VTYSH_LOG="$CASE/vtysh.log"
    export EVPN_BRIDGE_GATE_FILE="$CASE/gate"
    export EVPN_TEST_GUARD_DECISION_FILE="$CASE/evidence/guard-decisions.log"
    unset EVPN_INSTANCE
}

state() { printf '%s\n' "$@" >"$CASE/state/evpn0/state"; }
desired() { printf '%s\n' "$@" >"$CASE/state/evpn0/desired"; }
config_on() { printf 'evpn0\n' >"$CASE/config"; }
runtime_on() {
    mkdir -p "$CASE/state/evpn0/frr"
    : >"$CASE/state/evpn0/frr/bgpd.conf"
    [ -e "$CASE/netns/evpn0" ] || : >"$CASE/netns/evpn0"
}
runtime_off() { rm -f "$CASE/state/evpn0/frr/bgpd.conf"; }

show() {
    (cd "$CASE" && bash "$SRC/evpn-show" "$@") >"$CASE/out" 2>&1
    printf '%s\n' "$?" >"$CASE/rc"
}
assert_rc() {
    local want=$1 desc=$2 got
    got=$(cat "$CASE/rc")
    if [ "$got" = "$want" ]; then ok; else bad "$desc (rc=$got want $want)"; fi
}
assert_out() {
    local pat=$1 desc=$2
    if grep -qF -- "$pat" "$CASE/out"; then ok; else
        bad "$desc (missing '$pat'; got: $(tr '\n' ' ' <"$CASE/out"))"
    fi
}
assert_vni_list() {
    local want=$1 desc=$2
    if [ "$want" = 1 ]; then
        if grep -qx '5101' "$CASE/out"; then ok; else bad "$desc (missing 5101)"; fi
    else
        if [ -s "$CASE/out" ]; then bad "$desc (unexpected output: $(cat "$CASE/out"))"; else ok; fi
    fi
}

# 1. Package installed, no configured instance.
setup_case no-instance
show status
assert_rc 1 "no-instance status exits nonzero"
assert_out 'EVPN is not configured on this system' "no-instance status diagnostic"
show vni
assert_rc 1 "no-instance vni exits nonzero"
assert_out 'EVPN is not configured on this system' "no-instance vni diagnostic"
show --list-vnis
assert_vni_list 0 "no-instance completion is empty"

# 2. Configured instance starting.
setup_case starting
config_on
desired 'vni.5101.mtu=1430'
state 'desired=running' 'observed=starting' 'phase=starting' 'generation=gen'
show status
assert_rc 0 "starting status succeeds"
assert_out 'Observed:          starting' "starting status reports observed"
assert_out 'configured but not running' "starting status diagnoses the runtime"
show vni
assert_rc 1 "starting vni exits nonzero"
assert_out 'configured but not running' "starting vni diagnostic"
show vni 5101
assert_rc 1 "starting filtered vni exits nonzero"
assert_out 'configured but not running' "starting filtered vni diagnostic"
show --list-vnis
assert_vni_list 1 "starting completion lists the configured VNI"

# 3. Healthy running instance.
setup_case healthy
config_on
desired 'vni.5101.mtu=1430'
runtime_on
state 'desired=running' 'observed=running' 'phase=committed' 'generation=gen' \
    'bgp_peers=1' 'bgp_established=1'
show status
assert_rc 0 "healthy status succeeds"
assert_out 'Observed:          running' "healthy status reports observed"
assert_out 'VNI 5101' "healthy status retrieves the VNI"
assert_out 'BGP EVPN summary' "healthy status retrieves the BGP summary"
show vni
assert_rc 0 "healthy vni succeeds"
assert_out 'VNI 5101' "healthy vni output"
show vni 5101
assert_rc 0 "healthy filtered vni succeeds"
assert_out 'VNI 5101' "healthy filtered vni output"
show mac 5101
assert_rc 0 "healthy filtered mac succeeds"
assert_out 'MAC 00:11:22:33:44:55' "healthy filtered mac output"
show bgp-summary
assert_rc 0 "healthy bgp summary succeeds"
assert_out 'BGP EVPN summary' "healthy bgp summary output"
show routes
assert_rc 0 "healthy routes succeeds"
assert_out 'BGP EVPN routes' "healthy routes output"
show resources
assert_rc 0 "healthy resources succeeds"
assert_out 'guard.cpu_percent' "healthy resources includes the CPU sample"
show reconciliation
assert_rc 0 "healthy reconciliation succeeds"
assert_out 'Readiness:' "healthy reconciliation includes readiness"
show --list-vnis
assert_vni_list 1 "healthy completion lists the VNI"
if grep -qx 'show evpn vni 5101' "$CASE/vtysh.log" &&
    grep -qx 'show evpn mac vni 5101' "$CASE/vtysh.log"; then
    ok
else
    bad "filtered VNI arguments were not delivered to vtysh"
fi

# 4. Configured but administratively disabled.
setup_case disabled
config_on
desired 'vni.5101.mtu=1430'
state 'desired=stopped' 'observed=stopped' 'phase=committed'
: >"$CASE/stopped"
show status
assert_rc 0 "disabled status succeeds"
assert_out 'Desired:           stopped' "disabled status reports desired state"
assert_out 'administratively disabled' "disabled status diagnoses the runtime"
show vni
assert_rc 1 "disabled vni exits nonzero"
assert_out 'configured but administratively disabled' "disabled vni diagnostic"
show --list-vnis
assert_vni_list 1 "disabled completion still lists the configured VNI"

# 5. Configured instance stopped by the resource guard.
setup_case guard-stopped
config_on
desired 'vni.5101.mtu=1430'
runtime_off
: >"$CASE/stopped"
state 'desired=running' 'observed=failed' 'phase=committed' 'generation=gen' \
    'failure=guard: resource stop threshold: cpu' 'guard.cpu_percent=78' \
    'guard.stop=cpu' 'guard.stop_at=2026-12-03T21:27:52Z' \
    'guard.cpu_metric=product-process' 'guard.cpu_processes=bgpd:123:100' \
    'guard.cpu_threshold=50' 'guard.cpu_window_seconds=60'
show status
assert_rc 0 "guard-stopped status succeeds"
assert_out 'Observed:          failed' "guard-stopped status reports observed"
assert_out 'Failure:           guard: resource stop threshold: cpu' "guard-stopped status reports the failure"
assert_out 'configured but not running' "guard-stopped status diagnoses the runtime"
show vni
assert_rc 1 "guard-stopped vni exits nonzero"
assert_out 'configured but not running' "guard-stopped vni is not reported as unconfigured"
assert_out 'guard: resource stop threshold: cpu' "guard-stopped vni includes the guard reason"
show resources
assert_rc 0 "guard-stopped resources succeeds"
assert_out 'guard.cpu_percent' "guard-stopped resources includes the CPU sample"
assert_out '78' "guard-stopped resources includes the measured value"
assert_out 'guard.stop_at' "guard-stopped resources includes the stop timestamp"
assert_out 'guard.cpu_processes' "guard-stopped resources includes process identities"
show reconciliation
assert_rc 0 "guard-stopped reconciliation succeeds"
assert_out 'Readiness:' "guard-stopped reconciliation includes readiness"
show --list-vnis
assert_vni_list 1 "guard-stopped completion lists the configured VNI"

# 6. Failed or degraded instance.
setup_case degraded
config_on
state 'desired=running' 'observed=degraded' 'phase=committed' \
    'failure=readiness timeout'
runtime_off
: >"$CASE/stopped"
show status
assert_rc 0 "degraded status succeeds"
assert_out 'Observed:          degraded' "degraded status reports observed"
assert_out 'Failure:           readiness timeout' "degraded status reports the failure"
show vni
assert_rc 1 "degraded vni exits nonzero"
assert_out 'configured but not running (degraded: readiness timeout)' "degraded vni diagnostic"

# 7. Missing owned namespace.
setup_case missing-namespace
config_on
state 'desired=running' 'observed=degraded' 'phase=committed' \
    'failure=owned namespace missing'
runtime_off
rm -f "$CASE/netns/evpn0"
: >"$CASE/stopped"
show status
assert_rc 0 "missing-namespace status succeeds"
assert_out 'Namespace:         evpn0 (absent)' "missing-namespace status reports the namespace"
assert_out 'owned namespace missing' "missing-namespace status reports the cause"
show vni
assert_rc 1 "missing-namespace vni exits nonzero"
assert_out 'configured but not running (degraded: owned namespace missing)' \
    "missing-namespace vni diagnostic"

# 8. Deleted instance: stale runtime state must not be presented as configured.
setup_case deleted
state 'desired=running' 'observed=running' 'phase=committed'
desired 'vni.5101.mtu=1430'
runtime_on
show status
assert_rc 1 "deleted status exits nonzero"
assert_out 'EVPN is not configured on this system (stale runtime state for evpn0)' \
    "deleted status is not presented as configured"
show vni
assert_rc 1 "deleted vni exits nonzero"
assert_out 'EVPN is not configured on this system' "deleted vni is not presented as configured"
show --list-vnis
assert_vni_list 0 "deleted completion is empty"

# 9. Active-config API unavailable: the runtime view is an explicit fallback.
setup_case api-unavailable
config_on
desired 'vni.5101.mtu=1430'
runtime_on
state 'desired=running' 'observed=running' 'phase=committed' 'generation=gen'
export EVPN_TEST_OP_FAIL=1
show status
assert_rc 0 "api-unavailable status succeeds"
assert_out 'Configuration:     active configuration unavailable; runtime state used' \
    "api-unavailable status discloses the fallback"
assert_out 'Observed:          running' "api-unavailable status uses runtime state"
show vni
assert_rc 0 "api-unavailable vni succeeds"
assert_out 'VNI 5101' "api-unavailable vni uses runtime state"
show --list-vnis
assert_vni_list 1 "api-unavailable completion uses runtime state"

finish
