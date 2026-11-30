#!/bin/bash
# Start/stop/fetch the ER-X Phase VII resource sampler.
#
# Usage:
#   ERX_HOST=ubnt@<router> ./monitor.sh start
#   ERX_HOST=ubnt@<router> ./monitor.sh stop
#   ERX_HOST=ubnt@<router> ./monitor.sh fetch > /tmp/erx-monitor.txt
#
# The sampler writes /tmp/vxres7-monitor.log on the ER-X at ~1 Hz:
# per-CPU and aggregate /proc/stat, MemAvailable, the Ethernet interrupt,
# NET_RX softirqs, softnet_stat, /proc/net/dev, /proc/mt7621/hw_nat and uptime.
# It is a monitor, not hard resource containment.

set -u

ERX_HOST=${ERX_HOST:-}
ACTION=${1:-}

die() { printf '%s\n' "$*" >&2; exit 1; }

[ -n "$ERX_HOST" ] || die "ERX_HOST is required"

run_remote() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" "sudo -n bash -c '$*'"
}

start() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n bash -s' <<'REMOTE'
cat > /tmp/vxres7-monitor.sh <<'MON'
#!/bin/sh
while [ -f /tmp/vxres7-monitor.run ]; do
  echo "T $(date +%s)"
  grep '^cpu' /proc/stat
  grep MemAvailable /proc/meminfo
  grep '1e100000.ethernet' /proc/interrupts
  grep 'NET_RX' /proc/softirqs
  cat /proc/net/softnet_stat
  cat /proc/net/dev
  cat /proc/mt7621/hw_nat
  uptime
  sleep 1
done
MON
chmod +x /tmp/vxres7-monitor.sh
rm -f /tmp/vxres7-monitor.run /tmp/vxres7-monitor.log
touch /tmp/vxres7-monitor.run
setsid /tmp/vxres7-monitor.sh > /tmp/vxres7-monitor.log 2>&1 < /dev/null &
echo monitor_started
REMOTE
}

stop() {
    run_remote 'rm -f /tmp/vxres7-monitor.run; sleep 2'
    printf '%s\n' "monitor_stopped"
}

fetch() {
    ssh -o BatchMode=yes -o ConnectTimeout=8 "$ERX_HOST" 'sudo -n cat /tmp/vxres7-monitor.log'
}

case "$ACTION" in
    start) start ;;
    stop) stop ;;
    fetch) fetch ;;
    *) die "usage: ERX_HOST=... $0 start|stop|fetch" ;;
esac
