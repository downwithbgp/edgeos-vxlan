#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
DIR=/tmp/reasonix-session-tmp-2361372741/b4
OUT=$DIR/block1
mkdir -p "$OUT"
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
run_erx() { $SSH "sudo -n bash -c '$*'"; }
erx_ns() { $SSH 'sudo -n ip netns exec vxres7 sh /tmp/b4-ns-counters.sh' 2>/dev/null; }
erx_phys() { $SSH 'sudo -n sh /tmp/b4-phys-counters.sh' 2>/dev/null; }
hostc() { sudo -n "$DIR/host-counters.sh" "$1" 2>/dev/null; }
M=2001:db8:60::1; A=2001:db8:60::2; B=2001:db8:60::3

start_servers() {
  sudo -n ip netns exec p7a pkill -x iperf3 2>/dev/null || true
  sudo -n ip netns exec p7b pkill -x iperf3 2>/dev/null || true
  run_erx 'ip netns exec vxres7 pkill -x iperf3 2>/dev/null || true'
  sleep 1
  sudo -n ip netns exec p7a iperf3 -s -B $A -D --logfile /tmp/b4a-iperf.log
  sudo -n ip netns exec p7b iperf3 -s -B $B -D --logfile /tmp/b4b-iperf.log
  run_erx "ip netns exec vxres7 iperf3 -s -B $M -D --logfile /tmp/b4erx-iperf.log"
  sleep 1
  echo "servers: A=$(sudo -n ip netns exec p7a pgrep -x iperf3 | wc -l) B=$(sudo -n ip netns exec p7b pgrep -x iperf3 | wc -l) M=$(run_erx 'ip netns exec vxres7 pgrep -x iperf3 | wc -l')"
}

client_run() { # client server proto size rate flows outfile
  local client=$1 server=$2 proto=$3 size=$4 rate=$5 flows=$6 out=$7
  local args=(-c "$server" -t 10 -P "$flows" --json)
  if [ "$proto" = udp ]; then args+=(-u -b "$rate" -l "$size"); fi
  if [ "$client" = erx ]; then
    run_erx "ip netns exec vxres7 iperf3 ${args[*]}" > "$out" 2>"$out.err"
  else
    sudo -n ip netns exec "p7$client" iperf3 "${args[@]}" > "$out" 2>"$out.err"
  fi
}

snap_state() { # label
  local l=$1
  run_erx 'R=/root.dev/vxres-20261130/root; ip netns exec vxres7 chroot $R /usr/bin/vtysh -c "show bgp l2vpn evpn summary"; ip netns exec vxres7 chroot $R /usr/bin/vtysh -c "show evpn vni 5001"; ip netns exec vxres7 ip -f bridge neigh show dev vxe7' > "$OUT/$l.erx-state" 2>/dev/null
  sudo -n ip netns exec p7a ip -f bridge neigh show dev vxe7r > "$OUT/$l.a-fdb" 2>/dev/null
  sudo -n ip netns exec p7b ip -f bridge neigh show dev vxe7r > "$OUT/$l.b-fdb" 2>/dev/null
}

run_case() { # case client server proto size rate flows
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

run_parallel() { # case c1 s1 proto size rate flows c2 s2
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

echo case,client,server,proto,size,rate,flows,start,end,rc > "$OUT/manifest.csv"
start_servers
snap_state start
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh start >/dev/null
sleep 2
run_case e02-tcp1-erx-a erx $A tcp 0 0 1
run_case e02-tcp1-erx-b erx $B tcp 0 0 1
run_case e02-tcp4-erx-a erx $A tcp 0 0 4
run_case e02-udp1400-50m-erx-a erx $A udp 1400 50M 1
run_case e02-udp1400-50m-erx-b erx $B udp 1400 50M 1
run_case e02-udp1400-200m-erx-a erx $A udp 1400 200M 1
run_case e02-udp64-10m-erx-a erx $A udp 64 10M 1
run_case e02-udp64-20m-erx-a erx $A udp 64 20M 1
run_case e02-rev-tcp1-a a $M tcp 0 0 1
run_case e02-rev-tcp1-b b $M tcp 0 0 1
run_case e02-rev-udp1400-50m-a a $M udp 1400 50M 1
run_parallel e03-tcp1-concurrent erx $A tcp 0 0 1 erx $B
run_parallel e03-udp1400-50m-concurrent erx $A udp 1400 50M 1 erx $B
run_parallel e05-tcp1-bidir-a erx $A tcp 0 0 1 a $M
run_parallel e05-tcp1-bidir-b erx $B tcp 0 0 1 b $M
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh stop >/dev/null 2>&1
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh fetch > "$OUT/monitor.txt" 2>/dev/null
snap_state end
echo BLOCK1_DONE
