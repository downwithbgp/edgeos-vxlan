#!/bin/bash
# Phase VIII-A HNAT flow-binding and forwarding-decision observations.
#
# Usage: ERX_HOST=ubnt@<router> ./flow-bind.sh [outdir]
#
# All route/firewall mutations are confined to the experimental vxres7
# namespace on the ER-X. Production routing, firewall, BGP and Route64 are not
# touched. The script restores the research route and removes the experimental
# firewall rule before exiting.

set -u

ERX_HOST=${ERX_HOST:-}
HERE=$(cd "$(dirname "$0")" && pwd)
OUTDIR=${1:-"$HERE/../evidence/phase8a/flowbind"}
BIN=${BIN:-"$HERE/../evidence/phase8a/bin"}
REPORT=$OUTDIR/flowbind-results.txt
FAST=${FLOWBIND_FAST:-0}
mkdir -p "$OUTDIR"

[ -n "$ERX_HOST" ] || { printf '%s\n' "ERX_HOST is required" >&2; exit 1; }
if [ "$(id -u)" -eq 0 ]; then run() { "$@"; }; else run() { sudo -n "$@"; }; fi
command -v jq >/dev/null 2>&1 || true

remote_simple() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /tmp/phase8-flowbind-remote.sh $*"
}
remote_capture() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /tmp/phase8-flowbind-remote.sh capture-start '$1'"
}
remote_action() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /tmp/phase8-flowbind-remote.sh '$1'"
}

install_remote() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n bash -c 'cat > /tmp/phase8-flowbind-remote.sh && chmod 700 /tmp/phase8-flowbind-remote.sh'" \
        <"$HERE/remote.sh"
}

parse_recv() { sed -n 's/.*received=\([0-9]*\).*/\1/p' "$1"; }
parse_sent() { sed -n 's/.*sent=\([0-9]*\).*/\1/p' "$1"; }
parse_lost() { sed -n 's/.*lost_total=\([0-9]*\).*/\1/p' "$1"; }

send_count() {
    local port=$1 size=$2 pps=$3 dur=$4 tag=$5
    run ip netns exec p7b "$BIN/seqrecv" -4 -p "$port" -t 4 -q >"$OUTDIR/$tag.recv" 2>&1 &
    local rpid=$!
    sleep 0.3
    run ip netns exec p7a "$BIN/seqgen" -4 -d 203.0.113.2 -p "$port" -l "$size" \
        -t "$dur" -r "$pps" >"$OUTDIR/$tag.sent" 2>&1
    wait "$rpid" 2>/dev/null || true
    printf '%s %s\n' "$(parse_sent "$OUTDIR/$tag.sent")" "$(parse_recv "$OUTDIR/$tag.recv")"
}

bind_capture() {
    local name=$1 filter=$2 family=$3 port=$4
    local result
    remote_capture "$filter" >/dev/null
    if [ "$family" = 4 ]; then
        run ip netns exec p7a "$BIN/seqgen" -4 -d 203.0.113.2 -p "$port" -l 64 -t 2 -r 100 \
            >"$OUTDIR/bind-$name.sent" 2>&1
    else
        run ip netns exec p7a "$BIN/seqgen" -6 -d 2001:db8:7b::2 -p "$port" -l 64 -t 2 -r 100 \
            >"$OUTDIR/bind-$name.sent" 2>&1
    fi
    sleep 0.5
    result=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /tmp/phase8-flowbind-remote.sh capture-stop" 2>/dev/null)
    printf 'bind-%s sent=%s %s\n' "$name" "$(parse_sent "$OUTDIR/bind-$name.sent")" "$result" | tee -a "$REPORT"
}

tcp_bind_capture() {
    local result
    run ip netns exec p7b iperf3 -s -p 5201 >"$OUTDIR/tcp-bind-server.log" 2>&1 &
    local spid=$!
    sleep 1
    remote_capture 'tcp and host 198.51.100.2 and host 203.0.113.2 and port 5201' >/dev/null
    run ip netns exec p7a iperf3 -c 203.0.113.2 -p 5201 -t 2 --json >"$OUTDIR/tcp-bind.json" 2>&1
    sleep 0.5
    result=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /tmp/phase8-flowbind-remote.sh capture-stop" 2>/dev/null)
    kill "$spid" 2>/dev/null || true
    printf 'bind-tcp4 %s\n' "$result" | tee -a "$REPORT"
}

midflow_route() {
    local port=22010
    run ip netns exec p7b "$BIN/seqrecv" -4 -p "$port" -t 25 -q >"$OUTDIR/route-midflow.recv" 2>&1 &
    local rpid=$!
    sleep 0.3
    run ip netns exec p7a "$BIN/seqgen" -4 -d 203.0.113.2 -p "$port" -l 1400 -t 20 -r 4500 \
        >"$OUTDIR/route-midflow.sent" 2>&1 &
    local spid=$!
    sleep 9
    remote_simple route-remove >/dev/null
    sleep 10
    remote_simple route-restore >/dev/null
    wait "$spid" 2>/dev/null || true
    wait "$rpid" 2>/dev/null || true
    printf 'route-midflow sent=%s received=%s lost=%s\n' \
        "$(parse_sent "$OUTDIR/route-midflow.sent")" \
        "$(parse_recv "$OUTDIR/route-midflow.recv")" \
        "$(parse_lost "$OUTDIR/route-midflow.recv")" | tee -a "$REPORT"
}

midflow_firewall() {
    local port=22011
    run ip netns exec p7b "$BIN/seqrecv" -4 -p "$port" -t 25 -q >"$OUTDIR/fw-midflow.recv" 2>&1 &
    local rpid=$!
    sleep 0.3
    run ip netns exec p7a "$BIN/seqgen" -4 -d 203.0.113.2 -p "$port" -l 1400 -t 20 -r 4500 \
        >"$OUTDIR/fw-midflow.sent" 2>&1 &
    local spid=$!
    sleep 9
    remote_simple fw-add >/dev/null
    sleep 6
    remote_simple fw-list >"$OUTDIR/fw-midflow.counters" 2>&1
    sleep 4
    remote_simple fw-del >/dev/null
    wait "$spid" 2>/dev/null || true
    wait "$rpid" 2>/dev/null || true
    printf 'fw-midflow sent=%s received=%s lost=%s\n' \
        "$(parse_sent "$OUTDIR/fw-midflow.sent")" \
        "$(parse_recv "$OUTDIR/fw-midflow.recv")" \
        "$(parse_lost "$OUTDIR/fw-midflow.recv")" | tee -a "$REPORT"
    printf 'fw-midflow counters (DROP rule):\n' | tee -a "$REPORT"
    grep -E 'DROP|pkts' "$OUTDIR/fw-midflow.counters" | tee -a "$REPORT" || true
}

before_flow_controls() {
    local r
    remote_simple route-remove >/dev/null
    r=$(send_count 22020 64 100 1 route-before-drop)
    printf 'route-before-flow (removed) sent/recv=%s\n' "$r" | tee -a "$REPORT"
    remote_simple route-restore >/dev/null
    r=$(send_count 22021 64 100 1 route-before-restore)
    printf 'route-before-flow (restored) sent/recv=%s\n' "$r" | tee -a "$REPORT"
    remote_simple fw-add >/dev/null
    r=$(send_count 22022 64 100 1 fw-before-drop)
    printf 'fw-before-flow (drop) sent/recv=%s\n' "$r" | tee -a "$REPORT"
    remote_simple fw-list >"$OUTDIR/fw-before.counters" 2>&1
    grep -E 'DROP|pkts' "$OUTDIR/fw-before.counters" | tee -a "$REPORT" || true
    remote_simple fw-del >/dev/null
    r=$(send_count 22023 64 100 1 fw-before-restore)
    printf 'fw-before-flow (restored) sent/recv=%s\n' "$r" | tee -a "$REPORT"
}

expiry_test() {
    local port=22030
    remote_capture "udp and host 198.51.100.2 and host 203.0.113.2 and port $port" >/dev/null
    run ip netns exec p7a "$BIN/seqgen" -4 -d 203.0.113.2 -p "$port" -l 64 -t 2 -r 100 \
        -S 22099 >"$OUTDIR/expiry-first.sent" 2>&1
    sleep 0.5
    local first
    first=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /tmp/phase8-flowbind-remote.sh capture-stop" 2>/dev/null)
    printf 'expiry-first %s\n' "$first" | tee -a "$REPORT"
    printf 'expiry waiting 60 s ...\n' | tee -a "$REPORT"
    sleep 60
    remote_capture "udp and host 198.51.100.2 and host 203.0.113.2 and port $port" >/dev/null
    run ip netns exec p7a "$BIN/seqgen" -4 -d 203.0.113.2 -p "$port" -l 64 -t 2 -r 100 \
        -S 22099 >"$OUTDIR/expiry-second.sent" 2>&1
    sleep 0.5
    local second
    second=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" \
        "sudo -n /tmp/phase8-flowbind-remote.sh capture-stop" 2>/dev/null)
    printf 'expiry-second %s\n' "$second" | tee -a "$REPORT"
}

record_start() {
    local hash hw
    hash=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n sha256sum /config/config.boot' 2>/dev/null | awk '{print $1}')
    hw=$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n cat /proc/mt7621/hw_nat' 2>/dev/null)
    printf 'start config=%s hw_nat=%s mode=%s\n' "$hash" "$hw" "$([ "$FAST" = 1 ] && printf fast || printf full)" | tee "$REPORT"
}

install_remote
record_start

bind_capture udp4 "udp and host 198.51.100.2 and host 203.0.113.2 and port 22001" 4 22001
bind_capture udp6 "ip6 and host 2001:db8:7a::2 and host 2001:db8:7b::2 and port 22002" 6 22002
if [ "$FAST" != "1" ]; then
    tcp_bind_capture
fi
midflow_route
midflow_firewall
before_flow_controls
if [ "$FAST" != "1" ]; then
    expiry_test
fi

remote_simple route-restore >/dev/null 2>&1 || true
remote_simple fw-del >/dev/null 2>&1 || true
printf 'end route state:\n' | tee -a "$REPORT"
remote_simple route-show | tee -a "$REPORT"
printf 'end fw state:\n' | tee -a "$REPORT"
remote_simple fw-list | tee -a "$REPORT"
printf 'end config=%s hw_nat=%s\n' \
    "$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n sha256sum /config/config.boot' 2>/dev/null | awk '{print $1}')" \
    "$(ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n cat /proc/mt7621/hw_nat' 2>/dev/null)" | tee -a "$REPORT"
