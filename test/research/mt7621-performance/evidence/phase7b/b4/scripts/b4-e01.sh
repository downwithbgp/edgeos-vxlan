#!/bin/bash
source /tmp/reasonix-session-tmp-2361372741/b4/b4-common.sh
OUT=/tmp/reasonix-session-tmp-2361372741/b4/e01; export OUT; mkdir -p "$OUT"
D=$(cat /tmp/b4-frr-dir)
echo case,client,server,proto,size,rate,flows,start,end,rc > "$OUT/manifest.csv"
echo '=== stop B bgpd ==='
sudo -n kill -TERM "$(cat /var/run/frr/b4refb/bgpd.pid)" 2>/dev/null || true
sleep 8
$SSH 'sudo -n bash -c "R=/root.dev/vxres-20261130/root; ip netns exec vxres7 chroot \$R /usr/bin/vtysh -c \"show bgp l2vpn evpn summary\"; ip netns exec vxres7 chroot \$R /usr/bin/vtysh -c \"show evpn vni 5001\"; ip netns exec vxres7 ip -f bridge neigh show dev vxe7"' > "$OUT/one-vtep.erx-state" 2>/dev/null
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh start >/dev/null
sleep 2
run_case e01-tcp1-erx-a erx $A tcp 0 0 1
run_case e01-rev-tcp1-a a $M tcp 0 0 1
run_case e01-udp1400-100m-a a $M udp 1400 100M 1
run_case e01-udp64-10m-a a $M udp 64 10M 1
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh stop >/dev/null 2>&1
ERX_HOST=$ERX /home/vadim/edgeos-vxlan/test/research/mt7621-performance/monitor.sh fetch > "$OUT/monitor.txt" 2>/dev/null
echo '=== restart B bgpd ==='
sudo -n ip netns exec p7b env LD_LIBRARY_PATH="$D/lib" "$D/frr/bgpd" -d -N b4refb -f /etc/frr/b4refb/bgpd.conf -P 0 --log file:/tmp/b4refb-bgpd.log </dev/null >/dev/null 2>&1
sleep 10
$SSH 'sudo -n bash -c "R=/root.dev/vxres-20261130/root; ip netns exec vxres7 chroot \$R /usr/bin/vtysh -c \"show bgp l2vpn evpn summary\"; ip netns exec vxres7 chroot \$R /usr/bin/vtysh -c \"show evpn vni 5001\"; ip netns exec vxres7 ip -f bridge neigh show dev vxe7"' > "$OUT/two-vtep.erx-state" 2>/dev/null
echo E01_DONE
