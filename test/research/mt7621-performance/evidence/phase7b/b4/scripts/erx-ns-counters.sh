#!/bin/sh
for d in vxe7 mv7 tne7 tne7-p bre7; do
  r=$(cat /sys/class/net/$d/statistics/rx_packets 2>/dev/null)
  t=$(cat /sys/class/net/$d/statistics/tx_packets 2>/dev/null)
  rb=$(cat /sys/class/net/$d/statistics/rx_bytes 2>/dev/null)
  tb=$(cat /sys/class/net/$d/statistics/tx_bytes 2>/dev/null)
  rd=$(cat /sys/class/net/$d/statistics/rx_dropped 2>/dev/null)
  td=$(cat /sys/class/net/$d/statistics/tx_dropped 2>/dev/null)
  echo "$d $r $t $rb $tb $rd $td"
done
