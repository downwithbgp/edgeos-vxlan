#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
OUT=/tmp/reasonix-session-tmp-2361372741/b5
{
echo '=== host: stop B4 iperf3 ==='
for ns in p7a p7b; do sudo -n ip netns exec "$ns" pkill -x iperf3 2>/dev/null || true; done
echo '=== host: stop GoBGP ==='
for p in $(pgrep -f '^/home/vadim/frr-mips-lab/tools/gobgpd' 2>/dev/null); do sudo -n kill -TERM "$p" 2>/dev/null || true; done
echo '=== host: stop B4 reference FRR ==='
for ps in b4refa b4refb; do for d in bgpd zebra; do pid=$(cat /var/run/frr/$ps/$d.pid 2>/dev/null); if [ -n "$pid" ]; then sudo -n kill -TERM "$pid" 2>/dev/null || true; fi; done; done
sleep 3
echo '=== host: remove p7a/p7b ==='
sudo -n ip netns del p7a 2>/dev/null || true
sudo -n ip netns del p7b 2>/dev/null || true
echo '=== host: remove B4 FRR config/run/temp ==='
sudo -n rm -f /etc/frr/b4refa/*.conf /etc/frr/b4refb/*.conf /etc/frr/vtysh.conf 2>/dev/null || true
sudo -n rmdir /etc/frr/b4refa /etc/frr/b4refb 2>/dev/null || true
sudo -n rm -rf /var/run/frr/b4refa /var/run/frr/b4refb 2>/dev/null || true
sudo -n rm -f /tmp/b4refa-*.log /tmp/b4refb-*.log /tmp/gobgp-b4.toml /tmp/gobgp-b4.log /tmp/b4-frr-dir /tmp/b4-routegen-check 2>/dev/null || true
sudo -n rm -f /tmp/b4-*.sh /tmp/b4-*.py /tmp/b4-*.json /tmp/b4-*.err /tmp/b4-*.log /tmp/b4erx-iperf.log /tmp/b4-sha*.log 2>/dev/null || true
sudo -n rm -f /tmp/b4-frr.*/vtysh /tmp/b4-frr.*/frr/* 2>/dev/null || true
echo '=== ER-X: stop FRR/iperf3 and remove vxres7/runtime ==='
ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX" 'sudo -n bash -s' <<'REMOTE'
set -u
R=/root.dev/vxres-20261130/root
for p in bgpd staticd zebra mgmtd; do pid=$(cat "$R/var/run/frr/$p.pid" 2>/dev/null); if [ -n "$pid" ]; then kill -TERM "$pid" 2>/dev/null || true; fi; done
ip netns exec vxres7 pkill -x iperf3 2>/dev/null || true
sleep 3
umount "$R/proc" 2>/dev/null || true
umount "$R/dev" 2>/dev/null || true
ip netns del vxres7 2>/dev/null || true
rm -rf /root.dev/vxres-20261130
rm -f /tmp/b4-*.sh /tmp/b4-*.log /tmp/b4erx-iperf.log /tmp/vxres7-monitor* /tmp/minimal-mgmt-stabilized-stripped.tar.gz /tmp/minimal-mgmt-stabilized-stripped.SHA256SUMS
echo ERX_CLEANED
REMOTE
} > "$OUT/cleanup-raw.txt" 2>&1
echo CLEANUP_DONE
