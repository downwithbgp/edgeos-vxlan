#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Integrated guard-stop operational regression.
#
# One scenario runs the actual evpn-guard process through a deterministic PSS
# stop and then the actual native operational view.  The BGP daemon and
# systemd boundaries are modeled (a VTY JSON fixture and a systemctl fixture);
# the guard, state transition, decision record, evpn-show status and the
# configured-but-stopped diagnostics are the shipped implementations.
#
# Sequence: native configured instance -> running service with modeled
# established BGP -> actual resource-guard stop -> native status -> filtered
# VNI/MAC commands -> accurate configured-but-stopped diagnostics -> modeled
# restoration -> deletion.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-guard-stop-ops
SRC="$EVPN_TEST_SRC"
GUARD="$SRC/evpn-guard"
CASE=

cleanup() {
    local p
    for p in "${PIDS[@]:-}"; do
        [ -n "$p" ] && kill -TERM "$p" 2>/dev/null || true
    done
}
trap 'cleanup; rm -rf "$EVPN_TEST_TMP"' EXIT
PIDS=()

start_sleep() {
    sleep 300 >/dev/null 2>&1 &
    PIDS+=("$!")
    printf '%s\n' "$!"
}

state() { printf '%s\n' "$@" >"$CASE/state/evpn0/state"; }
desired() { printf '%s\n' "$@" >"$CASE/state/evpn0/desired"; }
config_on() { printf 'evpn0\n' >"$CASE/config"; }
runtime_on() {
    mkdir -p "$CASE/state/evpn0/frr"
    : >"$CASE/state/evpn0/frr/bgpd.conf"
    [ -e "$CASE/netns/evpn0" ] || : >"$CASE/netns/evpn0"
}

write_fake_stat() {
    local pid=$1 utime=$2 stime=$3 start=$4 pss=$5
    mkdir -p "$CASE/procroot/$pid"
    printf '%s (bgpd) S 1 1 1 0 -1 0 0 0 0 0 %s %s 0 0 20 0 1 0 %s 0 0\n' \
        "$pid" "$utime" "$stime" "$start" >"$CASE/procroot/$pid/stat"
    printf 'Pss: %s kB\n' "$pss" >"$CASE/procroot/$pid/smaps_rollup"
    printf 'VmRSS: %s kB\n' "$pss" >"$CASE/procroot/$pid/status"
}

write_daemons() {
    local mgmtd=$1 zebra=$2 bgpd=$3 supervisor=${4:-}
    {
        printf 'mgmtd=%s\n' "$mgmtd"
        printf 'zebra=%s\n' "$zebra"
        printf 'bgpd=%s\n' "$bgpd"
        [ -n "$supervisor" ] && printf 'supervisor=%s\n' "$supervisor"
    } >"$CASE/state/evpn0/daemons"
}

setup_case() {
    local name=$1 inode
    CASE="$EVPN_TEST_TMP/$name"
    mkdir -p "$CASE/state/evpn0" "$CASE/netns" "$CASE/bin" \
        "$CASE/runtime/current/bin" "$CASE/evidence" "$CASE/procroot" "$CASE/proc"
    : >"$CASE/netns/evpn0"
    inode=$(stat -c %i "$CASE/netns/evpn0")
    printf 'namespace|evpn0|inode=%s\n' "$inode" >"$CASE/state/evpn0/inventory"
    printf 'generation=gen\n' >"$CASE/state/evpn0/ready"
    : >"$CASE/state/evpn0/diagnostics"
    : >"$CASE/state/evpn0/daemons"
    : >"$CASE/systemctl.log"
    : >"$CASE/vtysh.log"
    : >"$CASE/evidence/guard-decisions.log"
    printf '1000\n' >"$CASE/now"
    printf 'cpu  0 0 0 1000 0 0 0 0 0 0\n' >"$CASE/proc/stat"
    ln -sfn /proc/uptime "$CASE/procroot/uptime"
    ln -sfn /proc/meminfo "$CASE/procroot/meminfo"
    write_gate "$CASE/gate"

    cat >"$CASE/bin/op-api" <<'EOS'
#!/bin/bash
if [ -s "${EVPN_TEST_OP_CONFIG:?}" ]; then
    printf 'set evpn0\n'
fi
exit 0
EOS
    cat >"$CASE/bin/ip" <<'EOS'
#!/bin/bash
case "${1:-}" in
    netns)
        shift
        case "${1:-}" in
            exec) shift; [ "$#" -gt 0 ] && shift; exec "$@" ;;
            list) echo evpn0 ;;
            *) exit 0 ;;
        esac
        ;;
    -n)
        shift; [ "$#" -gt 0 ] && shift
        case "${1:-}" in
            addr) printf '    inet6 2001:db8:10::1/64 scope global\n'; exit 0 ;;
            *) exit 0 ;;
        esac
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
    start|restart) rm -f "${EVPN_TEST_STOPPED:?}"; exit 0 ;;
    *) exit 0 ;;
esac
EOS
    cat >"$CASE/bin/evpn-addr" <<'EOS'
#!/bin/bash
case "${1:-}" in
    json-bgp-summary) printf 'peers=1 established=1\n'; exit 0 ;;
    json-addr-present) exit 0 ;;
    *) exit 0 ;;
esac
EOS
    cat >"$CASE/runtime/current/bin/vtysh" <<'EOS'
#!/bin/bash
cmd=
while [ "$#" -gt 0 ]; do
    case "$1" in
        -c) cmd=${2:-}; shift 2 ;;
        *) shift ;;
    esac
done
printf '%s\n' "$cmd" >>"${EVPN_TEST_VTYSH_LOG:?}"
case "$cmd" in
    'show bgp l2vpn evpn summary json') printf '{"peers":{"2001:db8:1d2::2":{"remoteAs":65010}}}\n' ;;
    'show evpn vni'|'show evpn vni 5101') printf 'VNI 5101 bridge vb5101\n' ;;
    'show evpn mac vni 5101') printf 'MAC 00:11:22:33:44:55\n' ;;
    'show bgp l2vpn evpn') printf 'BGP EVPN routes\n' ;;
    *) printf 'ok\n' ;;
esac
EOS
    printf '#!/bin/sh\nexit 0\n' >"$CASE/bin/sync"
    chmod +x "$CASE/bin/op-api" "$CASE/bin/ip" "$CASE/bin/systemctl" \
        "$CASE/bin/evpn-addr" "$CASE/runtime/current/bin/vtysh" "$CASE/bin/sync"

    export EVPN_TEST_MODE=1
    export PATH="$CASE/bin:$PATH"
    export EVPN_STATE_ROOT="$CASE/state"
    export EVPN_NETNS_DIR="$CASE/netns"
    export EVPN_IP="$CASE/bin/ip"
    export EVPN_ADDR="$CASE/bin/evpn-addr"
    export EVPN_SYSTEMCTL="$CASE/bin/systemctl"
    export EVPN_OP_API="$CASE/bin/op-api"
    export EVPN_TEST_OP_CONFIG="$CASE/config"
    export EVPN_LIBEXEC_DIR="$SRC"
    export EVPN_SBIN_DIR="$SRC"
    export EVPN_RUNTIME_CURRENT="$CASE/runtime/current"
    export EVPN_TEST_SYSTEMCTL_LOG="$CASE/systemctl.log"
    export EVPN_TEST_STOPPED="$CASE/stopped"
    export EVPN_TEST_VTYSH_LOG="$CASE/vtysh.log"
    export EVPN_TEST_GUARD_DECISION_FILE="$CASE/evidence/guard-decisions.log"
    export EVPN_BRIDGE_GATE_FILE="$CASE/gate"
    export EVPN_TEST_PROC_ROOT="$CASE/procroot"
    export EVPN_TEST_PROC_STAT="$CASE/proc/stat"
    export EVPN_TEST_NOW_FILE="$CASE/now"
    export EVPN_TEST_GUARD_INTERVAL=1
    export EVPN_TEST_CPU_STOP_SECONDS=2
    export EVPN_TEST_CPU_STOP_PERCENT=50
    export EVPN_TEST_CPU_STARTUP_SETTLE=0
    export EVPN_TEST_CPU_STARTUP_STOP_SECONDS=30
    export EVPN_TEST_CPU_STARTUP_STOP_PERCENT=95
    export EVPN_TEST_CPU_CAPACITY=4
    export EVPN_TEST_CLK_TCK=100
    unset EVPN_INSTANCE
    config_on
    desired 'vni.5101.mtu=1430'
    runtime_on
    state 'desired=running' 'observed=running' 'phase=committed' 'generation=gen' \
        'bgp_peers=1' 'bgp_established=1'
}

run_guard() {
    (cd "$CASE" && timeout --kill-after=5 10 bash "$GUARD" evpn0 \
        >"$CASE/guard.log" 2>&1; printf '%s\n' "$?" >"$CASE/guard.rc")
}

state_value() {
    awk -F= -v k="$1" '$1 == k { print substr($0, index($0, "=") + 1); exit }' \
        "$CASE/state/evpn0/state" 2>/dev/null
}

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
assert_not_out() {
    local pat=$1 desc=$2
    if grep -qF -- "$pat" "$CASE/out"; then
        bad "$desc (unexpected '$pat')"
    else
        ok
    fi
}

# Native configured instance with a running service and modeled established
# BGP.  The daemons are real sleep processes so PSS/identity sampling is
# current; the VTY and systemd answers are fixtures.
setup_case guard-stop
mgmtd=$(start_sleep); zebra=$(start_sleep); bgpd=$(start_sleep); sup=$(start_sleep)
write_daemons "$mgmtd" "$zebra" "$bgpd" "$sup"
for p in "$mgmtd" "$zebra" "$bgpd"; do
    start=$(awk '{print $22}' "/proc/$p/stat" 2>/dev/null)
    write_fake_stat "$p" 0 0 "$start" 23000
done

run_guard
[ "$(cat "$CASE/guard.rc")" = 1 ] &&
    ok "the actual guard stopped the instance" ||
    bad "the guard did not stop the instance (rc=$(cat "$CASE/guard.rc"))"
[ "$(state_value guard.stop)" = pss ] &&
    ok "the guard recorded the PSS stop condition" ||
    bad "the guard did not record the PSS stop condition"
[ "$(state_value observed)" = failed ] &&
    ok "the guard recorded observed=failed" ||
    bad "the guard did not record observed=failed"
case "$(state_value failure)" in
    *'guard: resource stop threshold: pss'*) ok ;;
    *) bad "the guard failure reason is not the PSS stop" ;;
esac
grep -q 'metric=pss' "$CASE/evidence/guard-decisions.log" &&
    grep -q 'value=69000' "$CASE/evidence/guard-decisions.log" &&
    grep -q 'threshold=65536' "$CASE/evidence/guard-decisions.log" &&
    ok "the guard decision names the PSS metric/value/threshold" ||
    bad "the guard decision does not explain the PSS stop"
[ -s "$CASE/evidence/guard-decisions.log" ] &&
    ok "the decision record survived the stopped instance" ||
    bad "the decision record did not survive the stop"
grep -q 'stop --no-block edgeos-evpn@evpn0.service' "$CASE/systemctl.log" &&
    ok "the guard requested the instance stop" ||
    bad "the guard did not request the instance stop"

# Native operational status after the actual stop.  The active configuration
# is read through the session-independent API; the runtime is not reported as
# never configured.
show status
assert_rc 0 "guard-stopped status succeeds"
assert_out 'Desired:           running' "status keeps the desired state"
assert_out 'Observed:          failed' "status reports the guard failure"
assert_out 'Service:           inactive' "status reports the inactive service"
assert_out 'Failure:           guard: resource stop threshold: pss' \
    "status names the PSS guard failure"
assert_out 'configured but not running' "status diagnoses the configured-but-stopped instance"
assert_not_out 'EVPN is not configured' "status does not claim the instance is unconfigured"

# Filtered VNI/MAC commands must return the accurate stopped diagnostic and
# must not query the stopped VTY.
show vni 5101
assert_rc 1 "filtered VNI command fails while stopped"
assert_out 'configured but not running' "filtered VNI reports configured but stopped"
assert_out 'guard: resource stop threshold: pss' "filtered VNI carries the guard reason"
assert_not_out 'EVPN is not configured' "filtered VNI is not reported as unconfigured"
show mac 5101
assert_rc 1 "filtered MAC command fails while stopped"
assert_out 'configured but not running' "filtered MAC reports configured but stopped"
assert_out 'guard: resource stop threshold: pss' "filtered MAC carries the guard reason"
assert_not_out 'EVPN is not configured' "filtered MAC is not reported as unconfigured"
if grep -qE 'show evpn (vni|mac)' "$CASE/vtysh.log"; then
    bad "a filtered operational command queried the stopped VTY"
else
    ok "stopped filtered commands do not query the VTY"
fi

# Resources expose the guard evidence after the transition.
show resources
assert_rc 0 "guard-stopped resources succeeds"
assert_out 'guard.pss_kb' "resources includes the PSS sample"
assert_out 'guard.rss_kb' "resources includes the independent RSS sample"
assert_out 'guard.memory_processes' "resources includes process identities"
assert_out 'guard.stop_at' "resources includes the stop timestamp"
assert_out 'pss' "resources includes the PSS stop condition"

# Modeled restoration: a fresh generation is published, the service is active
# and the operational view/commands recover.  The systemd/BGP boundary remains
# a fixture; the guard decision file is not rewritten.
rm -f "$CASE/stopped"
printf 'generation=gen2\nobserved=running\n' >"$CASE/state/evpn0/ready"
state 'desired=running' 'observed=running' 'phase=committed' 'generation=gen2' \
    'bgp_peers=1' 'bgp_established=1'
config_on
runtime_on
show status
assert_rc 0 "restored status succeeds"
assert_out 'Observed:          running' "restored status reports running"
assert_out 'Service:           active' "restored status reports the active service"
show vni 5101
assert_rc 0 "restored filtered VNI succeeds"
assert_out 'VNI 5101' "restored filtered VNI output"
show mac 5101
assert_rc 0 "restored filtered MAC succeeds"
assert_out 'MAC 00:11:22:33:44:55' "restored filtered MAC output"
grep -qx 'show evpn vni 5101' "$CASE/vtysh.log" &&
    grep -qx 'show evpn mac vni 5101' "$CASE/vtysh.log" &&
    ok "restored filtered commands reach the VTY" ||
    bad "restored filtered commands did not reach the VTY"
grep -q 'metric=pss' "$CASE/evidence/guard-decisions.log" &&
    ok "restoration does not overwrite the guard decision" ||
    bad "restoration overwrote the guard decision"

# Deletion: removing the active configuration and runtime state must not leave
# a phantom configured instance.
printf '' >"$CASE/config"
rm -rf "$CASE/state/evpn0" "$CASE/netns/evpn0"
show status
assert_rc 1 "deleted instance status fails"
assert_out 'EVPN is not configured on this system' "deleted instance is not presented as configured"

finish
