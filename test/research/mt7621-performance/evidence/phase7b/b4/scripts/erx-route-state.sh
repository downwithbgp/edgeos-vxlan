#!/bin/sh
R=/root.dev/vxres-20261130/root
V() { ip netns exec vxres7 chroot "$R" /usr/bin/vtysh "$@"; }
remote=$(V -c 'show evpn mac vni 5001' 2>/dev/null | grep -c remote)
rib=$(V -c 'show bgp l2vpn evpn' 2>/dev/null | grep -c '\*>')
fdb=$(ip netns exec vxres7 bridge fdb show dev vxe7 2>/dev/null | wc -l)
synth=$(ip netns exec vxres7 bridge fdb show dev vxe7 2>/dev/null | grep -c 'dst 2001:db8:7a::14')
echo "$remote $rib $fdb $synth"
grep MemAvailable /proc/meminfo
df -k /root.dev | tail -1
