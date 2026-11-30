#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
D=$(cat /tmp/b4-frr-dir)
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
echo '=== clear static FDB ==='
$SSH 'sudo -n bash -c "ip netns exec vxres7 bridge fdb flush dev vxe7 2>/dev/null || true"' 2>/dev/null
sudo -n ip netns exec p7a bridge fdb flush dev vxe7r 2>/dev/null || true
sudo -n ip netns exec p7b bridge fdb flush dev vxe7r 2>/dev/null || true
echo '=== write ER-X bgpd.conf ==='
$SSH 'sudo -n bash -s' 2>/dev/null <<'REMOTE'
R=/root.dev/vxres-20261130/root
cat > "$R/etc/frr/bgpd.conf" <<'CFG'
hostname erx-b4
!
router bgp 65010
 bgp router-id 10.0.0.11
 no bgp default ipv4-unicast
 neighbor 2001:db8:7a::2 remote-as 65010
 neighbor 2001:db8:7a::2 update-source mv7
 neighbor 2001:db8:7b::2 remote-as 65010
 neighbor 2001:db8:7b::2 update-source mv7
 !
 address-family l2vpn evpn
  neighbor 2001:db8:7a::2 activate
  neighbor 2001:db8:7b::2 activate
  advertise-all-vni
 exit-address-family
!
CFG
mountpoint -q "$R/proc" || mount --bind /proc "$R/proc"
mountpoint -q "$R/dev" || mount --bind /dev "$R/dev"
ip netns exec vxres7 chroot "$R" /usr/lib/frr/mgmtd -d -i /var/run/frr/mgmtd.pid -P 0 --log file:/var/log/frr/mgmtd.log </dev/null >/dev/null 2>&1
sleep 2
ip netns exec vxres7 chroot "$R" /usr/lib/frr/zebra -d -f /etc/frr/zebra.conf -z /var/run/frr/zserv.api -i /var/run/frr/zebra.pid -P 0 --log file:/var/log/frr/zebra.log </dev/null >/dev/null 2>&1
sleep 2
ip netns exec vxres7 chroot "$R" /usr/lib/frr/staticd -d -z /var/run/frr/zserv.api -i /var/run/frr/staticd.pid -P 0 --log file:/var/log/frr/staticd.log </dev/null >/dev/null 2>&1
sleep 1
ip netns exec vxres7 chroot "$R" /usr/lib/frr/bgpd -d -f /etc/frr/bgpd.conf -z /var/run/frr/zserv.api -i /var/run/frr/bgpd.pid -P 0 --log file:/var/log/frr/bgpd.log </dev/null >/dev/null 2>&1
REMOTE
echo '=== start reference FRR ==='
for ns in p7a p7b; do [ "$ns" = p7a ] && ps=b4refa || ps=b4refb; sudo -n ip netns exec $ns env LD_LIBRARY_PATH="$D/lib" "$D/frr/zebra" -d -N $ps -f /etc/frr/$ps/zebra.conf -P 0 --log file:/tmp/$ps-zebra.log </dev/null >/dev/null 2>&1; done
sleep 3
for ns in p7a p7b; do [ "$ns" = p7a ] && ps=b4refa || ps=b4refb; sudo -n ip netns exec $ns env LD_LIBRARY_PATH="$D/lib" "$D/frr/bgpd" -d -N $ps -f /etc/frr/$ps/bgpd.conf -P 0 --log file:/tmp/$ps-bgpd.log </dev/null >/dev/null 2>&1; done
sleep 10
$SSH 'sudo -n bash -s' 2>/dev/null <<'REMOTE'
R=/root.dev/vxres-20261130/root
V() { ip netns exec vxres7 chroot "$R" /usr/bin/vtysh "$@"; }
echo '=== bgp ==='; V -c 'show bgp l2vpn evpn summary' | tail -6
echo '=== vni ==='; V -c 'show evpn vni 5001' | grep -E 'Remote VTEP|::|Number of MACs'
echo '=== fdb ==='; ip netns exec vxres7 ip -f bridge neigh show dev vxe7 | grep -v PERMANENT | head -10
echo '=== pings ==='; for t in 2 3; do ip netns exec vxres7 ping -6 -I tne7-p -c 3 -W 2 2001:db8:60::$t 2>&1 | tail -2; done
REMOTE
