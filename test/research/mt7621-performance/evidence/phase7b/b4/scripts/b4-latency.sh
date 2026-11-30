#!/bin/bash
set -u
OUT=/tmp/reasonix-session-tmp-2361372741/b4/latency; mkdir -p "$OUT"
M=2001:db8:60::1
ping_case() {
  local label=$1
  sudo -n ip netns exec p7a ping -6 -I tnr7-p -c 50 -i 0.02 -W 1 "$M" > "$OUT/$label.ping" 2>&1
  echo "$label done"
}
ping_case idle
echo '=== moderate 50M load ==='
sudo -n ip netns exec p7a iperf3 -c "$M" -u -b 50M -l 1400 -t 12 --fq-rate 50M --json > "$OUT/load-50m.json" 2>/dev/null &
lp=$!
sleep 2
ping_case load-50m
wait $lp
echo '=== near-ceiling 100M load ==='
sudo -n ip netns exec p7a iperf3 -c "$M" -u -b 100M -l 1400 -t 12 --fq-rate 100M --json > "$OUT/load-100m.json" 2>/dev/null &
lp=$!
sleep 2
ping_case load-100m
wait $lp
ping_case after
echo LATENCY_DONE
