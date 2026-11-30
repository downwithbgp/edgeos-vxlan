#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
DIR=/tmp/reasonix-session-tmp-2361372741/b4
OUT=$DIR/static; mkdir -p "$OUT"
SSH="ssh -o BatchMode=yes -o ConnectTimeout=8 $ERX"
$SSH 'sudo -n bash -s' > "$OUT/quiescent-frr.txt" 2>/dev/null <<'REMOTE'
R=/root.dev/vxres-20261130/root
snap() {
  for p in mgmtd zebra staticd bgpd; do
    pid=$(cat "$R/var/run/frr/$p.pid" 2>/dev/null)
    [ -n "$pid" ] && [ -r "/proc/$pid/stat" ] || { echo "PROC $p none"; continue; }
    awk -v p="$p" '{print "PROC "p" "$14" "$15}' "/proc/$pid/stat"
    awk -v p="$p" '/VmRSS/{print "RSS "p" "$2}' "/proc/$pid/status"
  done
  awk '/^cpu /{print "CPU "$2" "$3" "$4" "$5" "$6" "$7" "$8" "$9" "$10}' /proc/stat
  grep MemAvailable /proc/meminfo
  df -k /root.dev | tail -1
  du -sk "$R/var/log/frr" 2>/dev/null | awk '{print "LOGDIR_KB "$1}'
}
echo "=== BEFORE $(date +%s) ==="; snap
sleep 20
echo "=== AFTER $(date +%s) ==="; snap
REMOTE
echo '=== stop ER-X FRR ==='
$SSH 'sudo -n bash -s' 2>/dev/null <<'REMOTE'
R=/root.dev/vxres-20261130/root
for p in bgpd staticd zebra mgmtd; do pid=$(cat "$R/var/run/frr/$p.pid" 2>/dev/null); [ -n "$pid" ] && kill -TERM "$pid" 2>/dev/null; done
sleep 5
for p in mgmtd zebra staticd bgpd; do pid=$(cat "$R/var/run/frr/$p.pid" 2>/dev/null); [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && echo "$p still-running" || echo "$p stopped"; done
REMOTE
echo '=== stop reference FRR ==='
for ps in b4refa b4refb; do
  sudo -n sh -c "for d in bgpd zebra; do pid=\$(cat /var/run/frr/$ps/\$d.pid 2>/dev/null); [ -n \"\$pid\" ] && kill -TERM \$pid 2>/dev/null; done"
done
sleep 4
echo '=== static FDB ==='
$SSH 'sudo -n bash -s' 2>/dev/null <<'REMOTE'
set -u
ip netns exec vxres7 bridge fdb flush dev vxe7 2>/dev/null || true
ip netns exec vxres7 bridge fdb add 9a:d6:be:25:2d:24 dev vxe7 dst 2001:db8:7a::2 2>&1 || true
ip netns exec vxres7 bridge fdb add 36:36:6d:6e:c4:cf dev vxe7 dst 2001:db8:7b::2 2>&1 || true
ip netns exec vxres7 bridge fdb add 00:00:00:00:00:00 dev vxe7 dst 2001:db8:7a::2 2>&1 || true
ip netns exec vxres7 bridge fdb add 00:00:00:00:00:00 dev vxe7 dst 2001:db8:7b::2 2>&1 || true
ip netns exec vxres7 bridge fdb show dev vxe7 | grep -v PERMANENT | head -12
REMOTE
sudo -n ip netns exec p7a bridge fdb flush dev vxe7r 2>/dev/null || true
sudo -n ip netns exec p7a bridge fdb add 16:b4:c7:b9:97:55 dev vxe7r dst 2001:db8:7a::1 2>&1 || true
sudo -n ip netns exec p7a bridge fdb add 00:00:00:00:00:00 dev vxe7r dst 2001:db8:7a::1 2>&1 || true
sudo -n ip netns exec p7a bridge fdb show dev vxe7r | grep -v PERMANENT | head -6
sudo -n ip netns exec p7b bridge fdb flush dev vxe7r 2>/dev/null || true
sudo -n ip netns exec p7b bridge fdb add 16:b4:c7:b9:97:55 dev vxe7r dst 2001:db8:7a::1 2>&1 || true
sudo -n ip netns exec p7b bridge fdb add 00:00:00:00:00:00 dev vxe7r dst 2001:db8:7a::1 2>&1 || true
sudo -n ip netns exec p7b bridge fdb show dev vxe7r | grep -v PERMANENT | head -6
echo STATIC_READY
