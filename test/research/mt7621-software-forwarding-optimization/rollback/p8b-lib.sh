#!/bin/bash
# Shared runtime-value accessors for the Phase VIII-B rollback.
#
# Sourced by p8b-snapshot.sh, p8b-rollback.sh and p8b-apply.sh. Every value is
# read from, or written to, a documented kernel interface. There is no EdgeOS
# configuration, `commit`, `save`, module reload or reboot anywhere in this
# directory.
#
# Snapshot record format: type<TAB>key<TAB>value
#   rps, rps_flow, xps, sysctl, irq_smp   mutable (restored)
#   irq_smp_list, irq_effective           verification only
#   config_sha256, hw_nat, offload_*,
#   firewall*_sha, ipset_*, bgp_*,
#   route64_*, vxlan41913                 verification only

p8b_current() {
    local type=$1 key=$2
    case "$type" in
        rps)
            cat "/sys/class/net/$key/queues/rx-0/rps_cpus" 2>/dev/null
            ;;
        rps_flow)
            cat "/sys/class/net/$key/queues/rx-0/rps_flow_cnt" 2>/dev/null
            ;;
        xps)
            cat "/sys/class/net/$key/queues/tx-0/xps_cpus" 2>/dev/null
            ;;
        sysctl)
            sysctl -n "$key" 2>/dev/null
            ;;
        irq_smp)
            cat "/proc/irq/$key/smp_affinity" 2>/dev/null
            ;;
        irq_smp_list)
            cat "/proc/irq/$key/smp_affinity_list" 2>/dev/null
            ;;
        irq_effective)
            cat "/proc/irq/$key/effective_affinity" 2>/dev/null
            ;;
        config_sha256)
            sha256sum /config/config.boot 2>/dev/null | awk '{print $1}'
            ;;
        hw_nat)
            cat /proc/mt7621/hw_nat 2>/dev/null
            ;;
        offload_hwnat)
            /usr/sbin/ubnt-adk show-offload 2>/dev/null \
                | grep -c 'HWNAT offload module: loaded'
            ;;
        offload_ipsec)
            /usr/sbin/ubnt-adk show-offload 2>/dev/null \
                | grep -c 'IPSec offload module: loaded'
            ;;
        firewall4_sha)
            iptables-save 2>/dev/null | grep '^-A' | sha256sum | awk '{print $1}'
            ;;
        firewall6_sha)
            ip6tables-save 2>/dev/null | grep '^-A' | sha256sum | awk '{print $1}'
            ;;
        ipset_count)
            ipset list -n 2>/dev/null | wc -l | tr -d ' '
            ;;
        ipset_sha)
            ipset save 2>/dev/null | sha256sum | awk '{print $1}'
            ;;
        bgp_established)
            {
                /opt/vyatta/bin/vyatta-op-cmd-wrapper show ip bgp summary 2>/dev/null
                /opt/vyatta/bin/vyatta-op-cmd-wrapper show ipv6 bgp summary 2>/dev/null
            } | grep -c 'Established'
            ;;
        route64_rules_sha)
            ip -6 rule 2>/dev/null | sha256sum | awk '{print $1}'
            ;;
        route64_v6_routes)
            ip -6 route show table 41913 2>/dev/null | wc -l | tr -d ' '
            ;;
        route64_v4_routes)
            ip route show table 41913 2>/dev/null | wc -l | tr -d ' '
            ;;
        vxlan41913)
            if ip link show vxlan41913 up >/dev/null 2>&1; then
                printf 'up'
            else
                printf 'down'
            fi
            ;;
        *)
            return 2
            ;;
    esac
}

p8b_write() {
    local type=$1 key=$2 value=$3
    case "$type" in
        rps)
            printf '%s\n' "$value" >"/sys/class/net/$key/queues/rx-0/rps_cpus"
            ;;
        rps_flow)
            printf '%s\n' "$value" >"/sys/class/net/$key/queues/rx-0/rps_flow_cnt"
            ;;
        xps)
            printf '%s\n' "$value" >"/sys/class/net/$key/queues/tx-0/xps_cpus"
            ;;
        sysctl)
            printf '%s\n' "$value" >"/proc/sys/$(printf '%s' "$key" | tr '.' '/')"
            ;;
        irq_smp)
            printf '%s\n' "$value" >"/proc/irq/$key/smp_affinity"
            ;;
        *)
            return 2
            ;;
    esac
}

p8b_mutable() {
    case "$1" in
        rps | rps_flow | xps | sysctl | irq_smp) return 0 ;;
        *) return 1 ;;
    esac
}
