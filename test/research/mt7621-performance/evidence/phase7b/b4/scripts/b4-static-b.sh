#!/bin/bash
source /tmp/reasonix-session-tmp-2361372741/b4/b4-common.sh
OUT=/tmp/reasonix-session-tmp-2361372741/b4/static; export OUT; mkdir -p "$OUT"
echo case,client,server,proto,size,rate,flows,start,end,rc > "$OUT/manifest.csv"
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh start >/dev/null
sleep 2
run_case static-tcp1-erx-a erx $A tcp 0 0 1
run_case static-rev-tcp1-a a $M tcp 0 0 1
run_case static-tcp1-erx-b erx $B tcp 0 0 1
run_case static-udp1400-100m-a a $M udp 1400 100M 1
run_case static-udp64-10m-a a $M udp 64 10M 1
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh stop >/dev/null 2>&1
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh fetch > "$OUT/monitor.txt" 2>/dev/null
echo STATIC_CASES_DONE
