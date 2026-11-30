#!/bin/bash
# Phase VIII-A read-only production baseline capture.
#
# Usage: ERX_HOST=ubnt@<router> ./capture-baseline.sh > raw-baseline.txt
#
# The output contains raw production state. Keep the raw capture off-device and
# private; commit only a sanitized summary with the config/firewall hashes,
# counters and placeholder addressing. This script makes no configuration
# change and does not use `save`.

set -u

ERX_HOST=${ERX_HOST:-}
[ -n "$ERX_HOST" ] || { printf '%s\n' "ERX_HOST is required" >&2; exit 1; }

ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n bash -s' <<'REMOTE'
set -u
echo "=== DATE ==="; date -u; uptime
echo "=== VERSION ==="; cat /etc/version; uname -a
echo "=== CONFIG ==="
sha256sum /config/config.boot; stat -c '%s %y' /config/config.boot
/bin/cli-shell-api showCfg > /tmp/phase8-running.cfg 2>/tmp/phase8-running.err || true
sha256sum /tmp/phase8-running.cfg; wc -c < /tmp/phase8-running.cfg
echo "--- startup vs running effective diff ---"
diff -u <(sed -e 's/[[:space:]]\+$//' /config/config.boot) \
         <(sed -e 's/[[:space:]]\+$//' /tmp/phase8-running.cfg) | head -40 || true
echo "=== COMMIT HISTORY ==="
/opt/vyatta/bin/vyatta-op-cmd-wrapper show system commit 2>&1 | head -30 || true
echo "=== ACTIVE SESSIONS / USERS ==="
who 2>/dev/null || true
ps w 2>/dev/null | grep -E 'vbash|cli-shell|configure|my_commit' | grep -v grep || true
ps w 2>/dev/null | grep -E 'sshd:' | grep -v grep | wc -l
find /config /opt/vyatta/etc /var/run -maxdepth 3 -type d \
     \( -name '.sessions' -o -name 'sessions' \) 2>/dev/null
echo "=== OFFLOAD ==="
/usr/sbin/ubnt-adk show-offload 2>&1 || true
cat /proc/mt7621/hw_nat 2>/dev/null || true
grep -n -A4 -B1 'offload {' /config/config.boot || true
echo "=== BGP ==="
/opt/vyatta/bin/vyatta-op-cmd-wrapper show ip bgp summary 2>&1 | head -30 || true
/opt/vyatta/bin/vyatta-op-cmd-wrapper show ipv6 bgp summary 2>&1 | head -30 || true
/opt/vyatta/bin/vyatta-op-cmd-wrapper show ip bgp neighbors 2>&1 \
    | grep -E 'BGP neighbor|BGP state|Last reset|Notification' | head -20 || true
echo "=== ROUTE64 / VXLAN41913 ==="
ip -d link show vxlan41913 2>&1 || true
ip route show table 41913 2>&1 | head -20 || true
ip -6 route show table 41913 2>&1 | head -20 || true
ip rule 2>&1 | head -20 || true
ip -6 rule 2>&1 | head -20 || true
for t in 41913 main local; do
    printf '%s\n' "-- table $t v4: $(ip route show table "$t" 2>/dev/null | wc -l) v6: $(ip -6 route show table "$t" 2>/dev/null | wc -l)"
done
echo "=== INTERFACES ==="
ip -brief addr 2>&1
echo "--- routes ---"; ip route show 2>&1 | head -40
echo "--- v6 routes ---"; ip -6 route show 2>&1 | head -40
echo "--- links ---"; ip -d link show 2>&1 | grep -E '^[0-9]+:|vxlan|mtu|state' | head -80
echo "--- bridge ---"; bridge link 2>&1 | head -20 || true
echo "=== FIREWALL ==="
echo "v4 -A count: $(iptables-save 2>/dev/null | grep -c '^-A')"
echo "v6 -A count: $(ip6tables-save 2>/dev/null | grep -c '^-A')"
echo "v4 -A hash: $(iptables-save 2>/dev/null | grep '^-A' | sha256sum)"
echo "v6 -A hash: $(ip6tables-save 2>/dev/null | grep '^-A' | sha256sum)"
echo "ipset count: $(ipset list -n 2>/dev/null | wc -l)"
echo "ipset save hash: $(ipset save 2>/dev/null | sha256sum)"
echo "iptables tables: $(iptables-save 2>/dev/null | grep -c '^\*')"
echo "=== RESOURCES ==="
grep '^cpu' /proc/stat
grep -E 'MemTotal|MemAvailable|MemFree|Buffers|Cached' /proc/meminfo
df -k / /config /tmp 2>/dev/null
free 2>/dev/null || true
echo "=== CONNTRACK ==="
cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null
cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null
echo "=== KERNEL ERRORS ==="
cat /proc/sys/kernel/tainted 2>/dev/null
dmesg 2>/dev/null | grep -iE 'oom|out of memory|call trace|kernel panic|BUG:|WARNING:|alignment|segfault' | tail -40 || true
echo "=== COUNTERS ==="
cat /proc/net/dev
echo "--- softnet ---"; cat /proc/net/softnet_stat
echo "--- softirqs ---"; cat /proc/softirqs
echo "--- interrupts ---"; cat /proc/interrupts | head -20
echo "--- ethtool eth1 ---"; ethtool -S eth1 2>&1 | head -60 || true
echo "--- ethtool itf0 ---"; ethtool -S itf0 2>&1 | head -60 || true
echo "--- qdisc eth1 ---"; tc -s qdisc show dev eth1 2>&1 | head -30 || true
echo "--- snmp ---"; cat /proc/net/snmp
echo "--- netstat ---"; cat /proc/net/netstat
echo "=== PROCESSES ==="
ps w 2>/dev/null | head -40
echo "=== RESEARCH RESIDUE ==="
ip netns list 2>&1 | head -20
ip link show 2>&1 | grep -E 'mv7|vxres|vxe7|brv7|tn7' || true
ls -la /root.dev 2>/dev/null | head -20
ls -la /tmp 2>/dev/null | grep -E 'vxres|phase8|hnat|iperf|tcpdump' || true
REMOTE
