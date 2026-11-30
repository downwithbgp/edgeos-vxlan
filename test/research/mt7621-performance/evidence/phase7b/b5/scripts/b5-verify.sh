#!/bin/bash
set -u
ERX=${ERX_HOST:-}
[ -n "$ERX" ] || { echo "ERX_HOST is required" >&2; exit 1; }
OUT=/tmp/reasonix-session-tmp-2361372741/b5
{
echo '=== ER-X production verification ==='
ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX" 'sudo -n bash -s' <<'REMOTE'
set -u
echo '--- config ---'; sha256sum /config/config.boot; stat -c %s /config/config.boot
echo '--- firewall ---'; iptables-save | grep -c '^-A'; iptables-save | grep '^-A' | sha256sum; ip6tables-save | grep -c '^-A'; ip6tables-save | grep '^-A' | sha256sum; ipset list -n | wc -l
echo '--- bgp ---'; vtysh -c 'show bgp summary' 2>/dev/null | tail -6
echo '--- hwnat ---'; cat /proc/mt7621/hw_nat; /opt/vyatta/bin/vyatta-op-cmd-wrapper show ubnt offload 2>&1; /opt/vyatta/bin/vyatta-op-cmd-wrapper show configuration commands 2>/dev/null | grep -i offload
echo '--- namespaces ---'; ip netns list
echo '--- processes ---'; ps w | grep -E '[m]gmtd|[z]ebra|[s]taticd|[b]gpd|[i]perf3'
echo '--- runtime/tmp ---'; ls -d /root.dev/vxres-20261130 2>/dev/null || echo absent; ls /tmp/b4-* 2>/dev/null || true
echo '--- memory/storage ---'; grep -E 'MemTotal|MemAvailable' /proc/meminfo; df -k /root.dev /tmp | tail -2
echo '--- interfaces ---'; ip -br addr | head -20
echo '--- routes ---'; ip route; ip -6 route
echo '--- conntrack ---'; cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null; cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null
REMOTE
echo '=== host verification ==='
echo '--- namespaces ---'; ip netns list
echo '--- B4 processes (expect none) ---'; ps -eo pid,comm,args | grep -E '[g]obgpd|[b]4ref|[i]perf3' || true
echo '--- B4 FRR extraction (expect none running) ---'; pgrep -af '^/tmp/b4-frr' || true
echo '--- interfaces ---'; ip -br addr
echo '--- routes ---'; ip route; ip -6 route
echo '--- B4 config/run dirs (expect none) ---'; ls -d /etc/frr/b4ref* /var/run/frr/b4ref* 2>/dev/null || true
} > "$OUT/production-verification.txt" 2>&1
echo VERIFY_DONE
