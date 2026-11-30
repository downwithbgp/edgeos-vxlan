#!/bin/sh
ns=$1
for d in vxe7r brr7 tnr7 tnr7-p mva7 mvb7; do
  r=$(ip netns exec "$ns" cat /sys/class/net/$d/statistics/rx_packets 2>/dev/null)
  t=$(ip netns exec "$ns" cat /sys/class/net/$d/statistics/tx_packets 2>/dev/null)
  rb=$(ip netns exec "$ns" cat /sys/class/net/$d/statistics/rx_bytes 2>/dev/null)
  tb=$(ip netns exec "$ns" cat /sys/class/net/$d/statistics/tx_bytes 2>/dev/null)
  rd=$(ip netns exec "$ns" cat /sys/class/net/$d/statistics/rx_dropped 2>/dev/null)
  td=$(ip netns exec "$ns" cat /sys/class/net/$d/statistics/tx_dropped 2>/dev/null)
  echo "$d $r $t $rb $tb $rd $td"
done
