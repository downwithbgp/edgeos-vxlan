#!/bin/bash
source /tmp/reasonix-session-tmp-2361372741/b4/b4-common.sh
OUT=/tmp/reasonix-session-tmp-2361372741/b4/ramp2; export OUT; mkdir -p "$OUT"
echo case,client,server,proto,size,rate,flows,start,end,rc > "$OUT/manifest.csv"
run_extra() { # case client proto size rate extra
  local case=$1 client=$2 proto=$3 size=$4 rate=$5 extra=$6
  local st en rc
  st=$(date +%s)
  erx_ns > "$OUT/$case.erx-ns.before"; erx_phys > "$OUT/$case.erx-phys.before"
  hostc p7a > "$OUT/$case.a.before"; hostc p7b > "$OUT/$case.b.before"
  local args=(-c "$M" -t 10 -P 1 --json)
  if [ "$proto" = udp ]; then args+=(-u -b "$rate" -l "$size"); fi
  args+=($extra)
  sudo -n ip netns exec "p7$client" iperf3 "${args[@]}" > "$OUT/$case.json" 2>"$OUT/$case.json.err"
  rc=$?
  en=$(date +%s)
  erx_ns > "$OUT/$case.erx-ns.after"; erx_phys > "$OUT/$case.erx-phys.after"
  hostc p7a > "$OUT/$case.a.after"; hostc p7b > "$OUT/$case.b.after"
  echo "$case,$client,$M,$proto,$size,$rate,1,$st,$en,$rc" >> "$OUT/manifest.csv"
  echo "case=$case rc=$rc start=$st end=$en"
}
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh start >/dev/null
sleep 2
run_extra r2-udp1400-100m-fq-a a udp 1400 100M "--fq-rate 100M"
run_extra r2-udp1400-100m-p100-a a udp 1400 100M "--pacing-timer 100"
run_extra r2-udp64-10m-a a udp 64 10M ""
run_extra r2-udp64-20m-a a udp 64 20M ""
run_extra r2-udp64-40m-a a udp 64 40M ""
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh stop >/dev/null 2>&1
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh fetch > "$OUT/monitor.txt" 2>/dev/null
echo RAMP2_DONE
