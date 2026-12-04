#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Deterministic resource-guard regressions.
#
# The guard is exercised as the real process, with real subprocesses for the
# controlled CPU workload.  Time compression, the host /proc/stat fixture and
# the private per-process accounting root are inert unless EVPN_TEST_MODE=1.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-guard-resources
SRC="$EVPN_TEST_SRC"
GUARD="$SRC/evpn-guard"
CASE=
BUSY_PIDS=()
SLEEP_PIDS=()
HELPER_PIDS=()

cleanup_procs() {
    local f p
    for f in "$EVPN_TEST_TMP"/*/pids; do
        [ -f "$f" ] || continue
        while IFS= read -r p; do
            case "$p" in
                '' | *[!0-9]*) continue ;;
            esac
            kill -TERM "$p" 2>/dev/null || true
        done <"$f"
        rm -f "$f"
    done
    for p in "${HELPER_PIDS[@]:-}"; do kill -TERM "$p" 2>/dev/null || true; done
    for p in "${BUSY_PIDS[@]:-}"; do kill -TERM "$p" 2>/dev/null || true; done
    for p in "${SLEEP_PIDS[@]:-}"; do kill -TERM "$p" 2>/dev/null || true; done
    HELPER_PIDS=()
    BUSY_PIDS=()
    SLEEP_PIDS=()
}
trap 'cleanup_procs; rm -rf "$EVPN_TEST_TMP"' EXIT

start_sleep() {
    local p
    sleep 300 >/dev/null 2>&1 &
    p=$!
    printf '%s\n' "$p" >>"${CASE:?}/pids"
    printf '%s\n' "$p"
}

start_busy() {
    local p
    bash -c 'while :; do :; done' >/dev/null 2>&1 &
    p=$!
    printf '%s\n' "$p" >>"${CASE:?}/pids"
    printf '%s\n' "$p"
}

start_helper() {
    "$@" >/dev/null 2>&1 &
    HELPER_PIDS+=("$!")
    printf '%s\n' "$!"
}

state_value() {
    awk -F= -v k="$1" '$1 == k { print substr($0, index($0, "=") + 1); exit }' \
        "$CASE/state/evpn0/state" 2>/dev/null
}

assert_value() {
    local key=$1 want=$2 desc=$3 got
    got=$(state_value "$key")
    if [ "$got" = "$want" ]; then ok; else bad "$desc (got '$got' want '$want')"; fi
}

assert_present() {
    local key=$1 desc=$2
    if [ -n "$(state_value "$key")" ]; then ok; else bad "$desc (empty $key)"; fi
}

assert_no_stop() {
    local desc=$1
    if [ -n "$(state_value guard.stop)" ]; then
        bad "$desc (guard.stop=$(state_value guard.stop))"
    else
        ok
    fi
    if [ "$(state_value observed)" = failed ]; then
        bad "$desc (observed=failed)"
    else
        ok
    fi
    if grep -q '^stop' "$CASE/systemctl.log" 2>/dev/null; then
        bad "$desc (systemctl stop was called)"
    else
        ok
    fi
}

assert_cpu_below() {
    local desc=$1 limit=$2 value
    value=$(state_value guard.cpu_percent)
    if [ -n "$value" ] && [ "$value" -lt "$limit" ]; then
        ok
    else
        bad "$desc (guard.cpu_percent='$value' want < $limit)"
    fi
}

assert_cpu_at_least() {
    local desc=$1 minimum=$2 value
    value=$(state_value guard.cpu_percent)
    if [ -n "$value" ] && [ "$value" -ge "$minimum" ]; then
        ok
    else
        bad "$desc (guard.cpu_percent='$value' want >= $minimum)"
    fi
}

assert_cpu_stop() {
    local desc=$1 reason=${2:-cpu} stop observed failure percent
    stop=$(state_value guard.stop)
    observed=$(state_value observed)
    failure=$(state_value failure)
    percent=$(state_value guard.cpu_percent)
    if [ "$stop" = "$reason" ]; then ok; else bad "$desc (guard.stop='$stop' want '$reason')"; fi
    if [ "$observed" = failed ]; then ok; else bad "$desc (observed='$observed' want failed)"; fi
    case "$failure" in
        *"guard: resource stop threshold: $reason"*) ok ;;
        *) bad "$desc (failure='$failure')" ;;
    esac
    if [ -n "$percent" ] && [ "$percent" -gt 50 ]; then ok; else bad "$desc (guard.cpu_percent='$percent')"; fi
    assert_present guard.stop_at "$desc: stop timestamp"
    assert_present guard.cpu_metric "$desc: metric identity"
    assert_present guard.cpu_processes "$desc: process identities"
    if grep -q '^stop' "$CASE/systemctl.log" 2>/dev/null; then ok; else bad "$desc (systemctl stop was not called)"; fi
    if [ -s "$CASE/evidence/guard-decisions.log" ] &&
        grep -q 'metric=cpu' "$CASE/evidence/guard-decisions.log" &&
        grep -q 'threshold=' "$CASE/evidence/guard-decisions.log" &&
        grep -q 'processes=' "$CASE/evidence/guard-decisions.log"; then
        ok
    else
        bad "$desc (no bounded guard decision record)"
    fi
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

write_fake_stat() {
    local pid=$1 utime=$2 stime=$3 start=$4
    mkdir -p "$CASE/procroot/$pid"
    # /proc/<pid>/stat fields after the command name: $12=utime, $13=stime,
    # $20=starttime.  The guard parses by field position, not by process name.
    printf '%s (bgpd) S 1 1 1 0 -1 0 0 0 0 0 %s %s 0 0 20 0 1 0 %s 0 0\n' \
        "$pid" "$utime" "$stime" "$start" >"$CASE/procroot/$pid/stat"
    printf 'Pss: 1024 kB\n' >"$CASE/procroot/$pid/smaps_rollup"
    printf 'VmRSS: 1024 kB\n' >"$CASE/procroot/$pid/status"
}

enable_fake_proc() {
    export EVPN_TEST_PROC_ROOT="$CASE/procroot"
    ln -sfn /proc/uptime "$CASE/procroot/uptime"
    ln -sfn /proc/meminfo "$CASE/procroot/meminfo"
}

setup_case() {
    local name=$1 inode
    cleanup_procs
    CASE="$EVPN_TEST_TMP/$name"
    mkdir -p "$CASE/state/evpn0" "$CASE/netns" "$CASE/bin" "$CASE/runtime/bin" \
        "$CASE/proc" "$CASE/procroot" "$CASE/evidence"
    : >"$CASE/netns/evpn0"
    inode=$(stat -c %i "$CASE/netns/evpn0")
    printf 'namespace|evpn0|inode=%s\n' "$inode" >"$CASE/state/evpn0/inventory"
    printf 'desired=running\ngeneration=gen\nobserved=running\nphase=committed\nlast_good_generation=gen\n' \
        >"$CASE/state/evpn0/state"
    printf 'generation=gen\n' >"$CASE/state/evpn0/ready"
    : >"$CASE/state/evpn0/diagnostics"
    : >"$CASE/state/evpn0/daemons"
    : >"$CASE/systemctl.log"
    printf '1000\n' >"$CASE/now"
    printf 'cpu  0 0 0 1000 0 0 0 0 0 0\n' >"$CASE/proc/stat"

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
    cat >"$CASE/runtime/bin/vtysh" <<'EOS'
#!/bin/bash
printf '{"peers":1,"established":1}\n'
EOS
    printf '#!/bin/sh\nexit 0\n' >"$CASE/bin/sync"
    chmod +x "$CASE/bin/ip" "$CASE/bin/systemctl" "$CASE/bin/evpn-addr" \
        "$CASE/runtime/bin/vtysh" "$CASE/bin/sync"

    export EVPN_TEST_MODE=1
    export PATH="$CASE/bin:$PATH"
    export EVPN_STATE_ROOT="$CASE/state"
    export EVPN_NETNS_DIR="$CASE/netns"
    export EVPN_IP="$CASE/bin/ip"
    export EVPN_ADDR="$CASE/bin/evpn-addr"
    export EVPN_SYSTEMCTL="$CASE/bin/systemctl"
    export EVPN_LIBEXEC_DIR="$SRC"
    export EVPN_SBIN_DIR="$SRC"
    export EVPN_RUNTIME_CURRENT="$CASE/runtime/current"
    export EDGEOS_FRR_BIN_DIR="$CASE/runtime/bin"
    export EVPN_TEST_SYSTEMCTL_LOG="$CASE/systemctl.log"
    export EVPN_TEST_STOPPED="$CASE/stopped"
    export EVPN_TEST_GUARD_DECISION_FILE="$CASE/evidence/guard-decisions.log"
    export EVPN_TEST_PROC_STAT="$CASE/proc/stat"
    export EVPN_TEST_NOW_FILE="$CASE/now"
    export EVPN_TEST_GUARD_INTERVAL=1
    export EVPN_TEST_CPU_STOP_SECONDS=2
    export EVPN_TEST_CPU_STOP_PERCENT=50
    export EVPN_TEST_CPU_STARTUP_SETTLE=0
    export EVPN_TEST_CPU_STARTUP_STOP_SECONDS=30
    export EVPN_TEST_CPU_STARTUP_STOP_PERCENT=95
    export EVPN_TEST_CPU_CAPACITY=1
    export EVPN_TEST_CLK_TCK=100
    unset EVPN_TEST_PROC_ROOT EVPN_TEST_UPTIME_FILE EVPN_TEST_MEMINFO_FILE
    : >"$CASE/evidence/guard-decisions.log"
}

run_guard() {
    local limit=${1:-15}
    (cd "$CASE" && timeout --kill-after=5 "$limit" bash "$GUARD" evpn0 \
        >"$CASE/guard.log" 2>&1; printf '%s\n' "$?" >"$CASE/guard.rc")
}

# 1. Idle FRR-equivalent workload.  Use the target's four-core capacity so the
#    guard's own (now accounted) CPU is compared to device capacity, not one
#    compressed test core.
setup_case idle
export EVPN_TEST_CPU_CAPACITY=4
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_sleep)" "$(start_sleep)"
run_guard 6
assert_no_stop "idle FRR-equivalent workload is not stopped"
assert_value observed running "idle instance remains running"
assert_present guard.cpu_percent "idle sample records a product CPU percentage"
assert_cpu_below "idle product CPU stays below the stop threshold" 50
if state_value guard.cpu_processes | grep -q 'guard:'; then
    ok
else
    bad "the guard's own process and reaped-child CPU identity is missing"
fi

# 1b. RSS is an independent measurement, not a value that happens to be zero
#     whenever PSS is available.  The real sleep processes have a nonzero
#     VmRSS in /proc/<pid>/status.
setup_case rss-independent
export EVPN_TEST_CPU_CAPACITY=4
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_sleep)"
run_guard 6
assert_no_stop "RSS measurement does not stop an idle instance"
rss=$(state_value guard.rss_kb)
if [ -n "$rss" ] && [ "$rss" -gt 0 ]; then
    ok
else
    bad "guard.rss_kb is zero or absent while VmRSS is available (got '$rss')"
fi
assert_value guard.rss_missing 0 "RSS measurement records no missing process"

# 2. Short startup CPU burst.  The burst is visible to the metric but ends
#    before the bounded startup settle has elapsed.
setup_case startup-burst
export EVPN_TEST_CPU_STARTUP_SETTLE=3
# Use the target's four-core capacity so the guard's own CPU is measured
# against device capacity while the default 50 % steady policy remains active.
export EVPN_TEST_CPU_CAPACITY=4
busy=$(start_busy)
write_daemons "$(start_sleep)" "$(start_sleep)" "$busy"
start_helper bash -c "sleep 1; kill -TERM $busy 2>/dev/null || true; sleep 300" >/dev/null
run_guard 8
assert_no_stop "a short startup CPU burst is not classified as sustained overload"
assert_value observed running "startup-burst instance remains running"
assert_cpu_below "the short startup burst stays below the 50% steady threshold" 50

# 2b. Startup hard cap: a device-saturating burst still stops during settle.
setup_case startup-hard-cap
export EVPN_TEST_CPU_STARTUP_SETTLE=10
export EVPN_TEST_CPU_STARTUP_STOP_SECONDS=2
export EVPN_TEST_CPU_STARTUP_STOP_PERCENT=50
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_busy)"
run_guard 10
assert_cpu_stop "a device-saturating startup burst hits the startup hard cap" cpu-startup

# 3. Genuine sustained CPU overload.
setup_case sustained-overload
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_busy)"
run_guard 10
assert_cpu_stop "sustained product CPU overload stops the instance" cpu

# 4. Single-core saturation.
setup_case single-core
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_busy)"
run_guard 10
assert_cpu_stop "one saturated product process stops the instance" cpu
assert_cpu_at_least "single-core saturation is normalized to the one-core test capacity" 50

# 5. Multiple busy product processes.
setup_case multiple-busy
write_daemons "$(start_busy)" "$(start_busy)" "$(start_busy)" "$(start_busy)"
run_guard 10
assert_cpu_stop "several busy product processes stop the instance" cpu
assert_cpu_at_least "aggregate process CPU exceeds one core" 100

# 6. Process exit and PID reuse.  The same pid with a different start time is
#    a new process: its lifetime CPU must not be charged to the interval.
setup_case pid-reuse
enable_fake_proc
pid=$(start_sleep)
write_fake_stat "$pid" 100 0 100
write_daemons "$(start_sleep)" "$(start_sleep)" "$pid"
start_helper bash -c "sleep 1; printf '5000 0 200\n' >'$CASE/reuse'"
(
    while [ ! -r "$CASE/reuse" ]; do sleep 0.1; done
    read -r utime stime start <"$CASE/reuse"
    write_fake_stat "$pid" "$utime" "$stime" "$start"
) &
HELPER_PIDS+=("$!")
run_guard 7
assert_no_stop "a PID reuse between samples is not a CPU overload"
assert_present guard.cpu_processes "PID reuse keeps process identity evidence"
grep -q "bgpd:$pid:200" "$CASE/state/evpn0/state" && ok ||
    bad "PID reuse did not record the new process start time"

# 7. Process restart between samples.  A missing process followed by a new
#    start time is treated as a new baseline, not a spike.
setup_case process-restart
enable_fake_proc
pid=$(start_sleep)
write_fake_stat "$pid" 100 0 100
write_daemons "$(start_sleep)" "$(start_sleep)" "$pid"
start_helper bash -c "sleep 1; printf '20 0 300\n' >'$CASE/restart'"
(
    while [ ! -r "$CASE/restart" ]; do sleep 0.1; done
    rm -f "$CASE/procroot/$pid/stat"
    sleep 1
    read -r utime stime start <"$CASE/restart"
    write_fake_stat "$pid" "$utime" "$stime" "$start"
) &
HELPER_PIDS+=("$!")
run_guard 8
assert_no_stop "a process restart between samples is not a CPU overload"
grep -q "bgpd:$pid:300" "$CASE/state/evpn0/state" && ok ||
    bad "process restart did not rebaseline the restarted process"

# 8. Initial sample without a valid previous interval.
setup_case initial-sample
export EVPN_TEST_CPU_STOP_SECONDS=5
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_sleep)"
run_guard 2
assert_no_stop "the initial sample has no previous interval and cannot stop"
assert_value observed running "initial sample leaves the instance running"

# 9. Abnormally short sampling interval.  The sample must not divide by zero
#    or loop without a valid elapsed time.
setup_case short-interval
export EVPN_TEST_GUARD_INTERVAL=0
export EVPN_TEST_CPU_STOP_SECONDS=0
export EVPN_TEST_CPU_CAPACITY=4
# The zero guard interval makes the guard itself spin.  This case exists to
# prove the zero-interval arithmetic is safe, not to judge the steady-state
# policy; keep the stop threshold out of reach so the shell does not stop on
# its own test workload.
export EVPN_TEST_CPU_STOP_PERCENT=1000
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_sleep)"
run_guard 2
assert_no_stop "an abnormally short sampling interval does not stop"
if grep -qi 'division by zero\|syntax error\|unbound variable' "$CASE/guard.log" 2>/dev/null; then
    bad "short-interval guard reported a shell error"
else
    ok
fi

# 10. Missing or malformed process accounting.
setup_case missing-accounting
enable_fake_proc
pid=$(start_sleep)
write_daemons "$(start_sleep)" "$(start_sleep)" "$pid"
run_guard 5
assert_no_stop "missing process accounting does not fabricate an overload"
if [ "$(state_value guard.cpu)" = unavailable ] ||
    { [ -n "$(state_value guard.cpu_missing)" ] && [ "$(state_value guard.cpu_missing)" -gt 0 ]; }; then
    ok
else
    bad "missing process accounting was not recorded"
fi

# 11. Product supervisor and child accounting.
setup_case supervisor-child
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_busy)" "$(start_busy)"
run_guard 10
assert_cpu_stop "supervisor and child CPU are accounted together" cpu
grep -q 'supervisor:' "$CASE/state/evpn0/state" && ok ||
    bad "supervisor identity is missing from the CPU evidence"
assert_cpu_at_least "supervisor plus child exceeds one core" 100

# 12. Unrelated vendor and reference-peer processes are excluded.  This is the
#     deterministic R10 reproduction: the host-wide fixture reports 78% busy
#     while the product daemons are idle, so the old metric stops the instance.
setup_case unrelated-cpu
export EVPN_TEST_CPU_CAPACITY=4
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_sleep)"
unrelated=$(start_busy)
kill -0 "$unrelated" 2>/dev/null && ok || bad "unrelated CPU workload did not start"
start_helper bash -c "sleep 1.2; printf '1002\n' >'$CASE/now'; printf 'cpu  780 0 0 1220 0 0 0 0 0 0\n' >'$CASE/proc/stat'"
run_guard 6
assert_no_stop "unrelated host/reference CPU at 78% does not stop an idle product"
assert_cpu_below "unrelated host CPU is not attributed to the product" 50

# 13. Correct resource-stop transition and bounded decision evidence.
setup_case stop-transition
write_daemons "$(start_sleep)" "$(start_sleep)" "$(start_busy)"
run_guard 10
assert_cpu_stop "the guard records the complete CPU stop transition" cpu
if grep -q '^stop --no-block edgeos-evpn@evpn0.service' "$CASE/systemctl.log"; then
    ok
else
    bad "the guard did not request the instance stop"
fi
if grep -q 'reason=resource stop threshold: cpu' "$CASE/evidence/guard-decisions.log" &&
    grep -q 'window=' "$CASE/evidence/guard-decisions.log"; then
    ok
else
    bad "the guard decision record is missing the reason/window"
fi
if [ "$(stat -c %s "$CASE/evidence/guard-decisions.log")" -le $((64 * 1024)) ]; then
    ok
else
    bad "the guard decision record is unbounded"
fi

# 14. Recovery and operational status reporting after a guard stop.
EVPN_INSTANCE=evpn0 bash "$SRC/evpn-show" resources >"$CASE/resources.out" 2>&1 || true
EVPN_INSTANCE=evpn0 bash "$SRC/evpn-show" status >"$CASE/status.out" 2>&1 || true
grep -q 'guard.cpu_percent' "$CASE/resources.out" && ok ||
    bad "show evpn resources omits the CPU sample"
grep -q 'guard.stop_at' "$CASE/resources.out" && ok ||
    bad "show evpn resources omits the stop timestamp"
grep -q 'Failure:           guard: resource stop threshold: cpu' "$CASE/status.out" && ok ||
    bad "show evpn status omits the guard failure"
grep -q 'configured but not running' "$CASE/status.out" && ok ||
    bad "show evpn status does not diagnose the stopped runtime"

# 13b. A PSS stop must be recorded as a PSS decision with its own value and
#      threshold, not mislabelled with the CPU metric.  The guard's decision
#      record is persistent evidence; its permissions are bounded.
setup_case pss-stop
enable_fake_proc
pss_pids=()
for _ in 1 2 3; do
    p=$(start_sleep)
    write_fake_stat "$p" 0 0 100
    printf 'Pss: 23000 kB\n' >"$CASE/procroot/$p/smaps_rollup"
    printf 'VmRSS: 24000 kB\n' >"$CASE/procroot/$p/status"
    pss_pids+=("$p")
done
write_daemons "${pss_pids[0]}" "${pss_pids[1]}" "${pss_pids[2]}"
run_guard 8
assert_value guard.stop pss "PSS stop threshold is recorded"
if grep -q 'metric=pss' "$CASE/evidence/guard-decisions.log" &&
    grep -q 'value=69000' "$CASE/evidence/guard-decisions.log" &&
    grep -q 'threshold=65536' "$CASE/evidence/guard-decisions.log"; then
    ok
else
    bad "the PSS decision does not carry the PSS metric/value/threshold"
fi
if grep -q 'metric=cpu' "$CASE/evidence/guard-decisions.log"; then
    bad "the PSS decision is mislabelled as a CPU decision"
else
    ok
fi
if [ "$(stat -c %a "$CASE/evidence/guard-decisions.log")" = 640 ]; then
    ok
else
    bad "the guard decision record is not mode 0640"
fi


finish
