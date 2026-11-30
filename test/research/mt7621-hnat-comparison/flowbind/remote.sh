#!/bin/bash
# ER-X remote helper for Phase VIII-A flow-binding tests. Installed to /tmp.
# All mutations are confined to the experimental vxres7 namespace.
set -u
action=${1:-}
case "$action" in
    route-show)
        ip netns exec vxres7 ip route show
        ;;
    route-remove)
        ip netns exec vxres7 ip route del 203.0.113.0/24 dev mv7 2>/dev/null || true
        ;;
    route-restore)
        ip netns exec vxres7 ip route replace 203.0.113.0/24 dev mv7
        ;;
    fw-add)
        ip netns exec vxres7 iptables -I FORWARD -s 198.51.100.2 -d 203.0.113.2 -j DROP
        ;;
    fw-del)
        ip netns exec vxres7 iptables -D FORWARD -s 198.51.100.2 -d 203.0.113.2 -j DROP 2>/dev/null || true
        ;;
    fw-list)
        ip netns exec vxres7 iptables -L FORWARD -v -n -x
        ;;
    capture-start)
        filter=${2:-}
        rm -f /tmp/bind-mv7.txt /tmp/bind-eth1.txt /tmp/bind-mv7.pid /tmp/bind-eth1.pid
        ip netns exec vxres7 tcpdump -n -tt -c 400 -i mv7 "$filter" > /tmp/bind-mv7.txt 2>&1 &
        echo $! > /tmp/bind-mv7.pid
        tcpdump -n -tt -c 400 -i eth1 "$filter" > /tmp/bind-eth1.txt 2>&1 &
        echo $! > /tmp/bind-eth1.pid
        sleep 0.3
        ;;
    capture-stop)
        for f in /tmp/bind-mv7.pid /tmp/bind-eth1.pid; do
            if [ -f "$f" ]; then
                kill "$(cat "$f")" 2>/dev/null || true
            fi
        done
        sleep 0.5
        mv7=$(grep -cE '^[0-9]+\.[0-9]+ ' /tmp/bind-mv7.txt 2>/dev/null || true)
        eth1=$(grep -cE '^[0-9]+\.[0-9]+ ' /tmp/bind-eth1.txt 2>/dev/null || true)
        printf 'mv7=%s eth1=%s\n' "${mv7:-0}" "${eth1:-0}"
        ;;
    *)
        printf 'unknown action: %s\n' "$action" >&2
        exit 2
        ;;
esac
