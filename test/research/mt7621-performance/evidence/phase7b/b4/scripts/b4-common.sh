#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
DIR=/tmp/reasonix-session-tmp-2361372741/b4
OUT=${OUT:-$DIR/block1}
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
run_erx() { $SSH "sudo -n bash -c '$*'"; }
erx_ns() { $SSH 'sudo -n ip netns exec vxres7 sh /tmp/b4-ns-counters.sh' 2>/dev/null; }
erx_phys() { $SSH 'sudo -n sh /tmp/b4-phys-counters.sh' 2>/dev/null; }
hostc() { sudo -n "$DIR/host-counters.sh" "$1" 2>/dev/null; }
M=2001:db8:60::1; A=2001:db8:60::2; B=2001:db8:60::3
client_run() {
  local client=$1 server=$2 proto=$3 size=$4 rate=$5 flows=$6 out=$7
  local args=(-c "$server" -t 10 -P "$flows" --json)
  if [ "$proto" = udp ]; then args+=(-u -b "$rate" -l "$size"); fi
  if [ "$client" = erx ]; then
    run_erx "ip netns exec vxres7 iperf3 ${args[*]}" > "$out" 2>"$out.err"
  else
    sudo -n ip netns exec "p7$client" iperf3 "${args[@]}" > "$out" 2>"$out.err"
  fi
}
run_case() {
  local case=$1 client=$2 server=$3 proto=$4 size=$5 rate=$6 flows=$7
  local st en rc
  st=$(date +%s)
  erx_ns > "$OUT/$case.erx-ns.before"; erx_phys > "$OUT/$case.erx-phys.before"
  hostc p7a > "$OUT/$case.a.before"; hostc p7b > "$OUT/$case.b.before"
  client_run "$client" "$server" "$proto" "$size" "$rate" "$flows" "$OUT/$case.json"
  rc=$?
  en=$(date +%s)
  erx_ns > "$OUT/$case.erx-ns.after"; erx_phys > "$OUT/$case.erx-phys.after"
  hostc p7a > "$OUT/$case.a.after"; hostc p7b > "$OUT/$case.b.after"
  echo "$case,$client,$server,$proto,$size,$rate,$flows,$st,$en,$rc" >> "$OUT/manifest.csv"
  echo "case=$case rc=$rc start=$st end=$en"
}
run_parallel() {
  local case=$1 c1=$2 s1=$3 proto=$4 size=$5 rate=$6 flows=$7 c2=$8 s2=$9
  local st en
  st=$(date +%s)
  erx_ns > "$OUT/$case.erx-ns.before"; erx_phys > "$OUT/$case.erx-phys.before"
  hostc p7a > "$OUT/$case.a.before"; hostc p7b > "$OUT/$case.b.before"
  client_run "$c1" "$s1" "$proto" "$size" "$rate" "$flows" "$OUT/$case-1.json" &
  local p1=$!
  client_run "$c2" "$s2" "$proto" "$size" "$rate" "$flows" "$OUT/$case-2.json" &
  local p2=$!
  wait $p1; local r1=$?; wait $p2; local r2=$?
  en=$(date +%s)
  erx_ns > "$OUT/$case.erx-ns.after"; erx_phys > "$OUT/$case.erx-phys.after"
  hostc p7a > "$OUT/$case.a.after"; hostc p7b > "$OUT/$case.b.after"
  echo "$case,parallel,$s1/$s2,$proto,$size,$rate,$flows,$st,$en,$r1/$r2" >> "$OUT/manifest.csv"
  echo "case=$case rc=$r1/$r2 start=$st end=$en"
}
