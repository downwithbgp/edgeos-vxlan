#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
D=$(cat /tmp/b4-frr-dir)
OUT=/tmp/reasonix-session-tmp-2361372741/b4/multipoint; mkdir -p "$OUT"
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
erx() { $SSH "sudo -n bash -c '$*'"; }
her_case() {
  local label=$1
  sudo -n ip netns exec p7a tcpdump -i mva7 -nn -c 100 -w "$OUT/$label-a.pcap" 'ip6 and udp port 4789 and src host 2001:db8:7a::1' >/dev/null 2>&1 &
  local pa=$!
  sudo -n ip netns exec p7b tcpdump -i mvb7 -nn -c 100 -w "$OUT/$label-b.pcap" 'ip6 and udp port 4789 and src host 2001:db8:7a::1' >/dev/null 2>&1 &
  local pb=$!
  sleep 1
  erx 'ip netns exec vxres7 ping -6 -I tne7-p -c 20 -i 0.2 ff02::1' > "$OUT/$label-ping.txt" 2>&1
  sleep 2
  kill $pa $pb 2>/dev/null || true
  wait $pa $pb 2>/dev/null || true
  local ca=$(sudo -n ip netns exec p7a tcpdump -r "$OUT/$label-a.pcap" -nn 2>/dev/null | wc -l)
  local cb=$(sudo -n ip netns exec p7b tcpdump -r "$OUT/$label-b.pcap" -nn 2>/dev/null | wc -l)
  erx 'R=/root.dev/vxres-20261130/root; ip netns exec vxres7 chroot $R /usr/bin/vtysh -c "show evpn vni 5001"' > "$OUT/$label-vni.txt" 2>/dev/null
  erx 'ip netns exec vxres7 cat /sys/class/net/vxe7/statistics/rx_packets /sys/class/net/vxe7/statistics/tx_packets /sys/class/net/mv7/statistics/rx_packets /sys/class/net/mv7/statistics/tx_packets; cat /sys/class/net/eth1/statistics/tx_packets' > "$OUT/$label-erx-counters.txt" 2>/dev/null
  echo "$label,a=$ca,b=$cb"
}
echo '=== HER 2 VTEPs ==='
her_case her-2vtep
echo '=== stop B, HER 1 VTEP ==='
sudo -n kill -TERM "$(cat /var/run/frr/b4refb/bgpd.pid)" 2>/dev/null || true
sleep 8
her_case her-1vtep
echo '=== restart B ==='
sudo -n ip netns exec p7b env LD_LIBRARY_PATH="$D/lib" "$D/frr/bgpd" -d -N b4refb -f /etc/frr/b4refb/bgpd.conf -P 0 --log file:/tmp/b4refb-bgpd.log </dev/null >/dev/null 2>&1
sleep 10
echo HER_DONE
