#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
R=/tmp/reasonix-session-tmp-2361372741/b4/routegen/b4-routegen
OUT=/tmp/reasonix-session-tmp-2361372741/b4/routes
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
state() { $SSH 'sudo -n sh /tmp/b4-route-state.sh' 2>/dev/null; }
echo n,prep_ms,submit_ms,first_poll_s,remote_post,rib_post,fdb_post,synth_post,mem_post,bgp_updates,withdraw_submit_ms,synth_after > "$OUT/summary-1000.csv"
n=1000
pre=$(state | head -1); base=$(echo "$pre" | awk '{print $1}')
echo "batch $n base_remote=$base pre=$pre"
sudo -n ip netns exec p7a tcpdump -i mva7 -nn -w "$OUT/bgp-$n.pcap" 'tcp port 1179' >/dev/null 2>&1 &
tp=$!
sleep 1
addout=$(sudo -n ip netns exec p7a "$R" -n "$n" -addr 127.0.0.1:50052 2>&1)
prep=$(echo "$addout" | sed -n 's/.*prep_ms=\([0-9]*\).*/\1/p')
sub=$(echo "$addout" | sed -n 's/.*submit_ms=\([0-9]*\).*/\1/p')
echo "add $n: $addout"
first=""; remote=""; rib=""; fdb=""; synth=""; mem=""
for i in $(seq 1 120); do
  s=$(state); line=$(echo "$s" | head -1)
  remote=$(echo "$line" | awk '{print $1}'); rib=$(echo "$line" | awk '{print $2}')
  fdb=$(echo "$line" | awk '{print $3}'); synth=$(echo "$line" | awk '{print $4}')
  mem=$(echo "$s" | sed -n '2s/MemAvailable:[[:space:]]*\([0-9]*\).*/\1/p')
  if [ "$synth" -ge "$n" ]; then first=$i; break; fi
  sleep 1
done
echo "converged n=$n first_poll=${first:-timeout} remote=$remote rib=$rib fdb=$fdb synth=$synth mem=$mem"
$SSH 'sudo -n bash -c "ip netns exec vxres7 ping -6 -I tne7-p -c 3 -W 2 2001:db8:60::2; ip netns exec vxres7 ping -6 -I tne7-p -c 3 -W 2 2001:db8:60::3"' > "$OUT/$n-ping.txt" 2>&1
kill $tp 2>/dev/null || true; wait $tp 2>/dev/null || true
updates=$(tshark -r "$OUT/bgp-$n.pcap" -Y 'bgp.type==2 && ipv6.src==2001:db8:7a::14' -T fields -e frame.time_epoch 2>/dev/null | wc -l)
delout=$(sudo -n ip netns exec p7a "$R" -n "$n" -mode del -addr 127.0.0.1:50052 2>&1)
dsub=$(echo "$delout" | sed -n 's/.*submit_ms=\([0-9]*\).*/\1/p')
after=""
for i in $(seq 1 120); do
  after=$(state | head -1 | awk '{print $4}')
  [ "$after" -le 0 ] && break
  sleep 1
done
echo "withdraw n=$n: $delout synth_after=$after"
echo "$n,$prep,$sub,${first:-timeout},$remote,$rib,$fdb,$synth,$mem,$updates,$dsub,$after" >> "$OUT/summary-1000.csv"
echo ROUTE_1000_DONE
