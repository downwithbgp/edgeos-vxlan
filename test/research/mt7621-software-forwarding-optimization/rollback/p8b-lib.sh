#!/bin/bash
# Shared runtime-value accessors for the Phase VIII-B rollback.
#
# Sourced by p8b-snapshot.sh, p8b-rollback.sh and p8b-apply.sh. Every value is
# read from, or written to, a documented kernel interface. There is no EdgeOS
# configuration, `commit`, `save`, module reload or reboot anywhere in this
# directory.
#
# `P8B_ROOT` prefixes the kernel/proc paths and is empty on the target. The
# isolated regression tests set it to a temporary tree so the real scripts can
# be exercised off-device. `P8B_TEST_MODE=1` also short-circuits the
# production-only identity probes (offload/firewall/BGP/Route64), which cannot
# be mocked meaningfully.
#
# Snapshot record format: type<TAB>key<TAB>value
#   rps, rps_flow, xps, sysctl, irq_smp   mutable (restored)
#   irq_smp_list, irq_effective           verification only
#   config_sha256, hw_nat, offload_*,
#   firewall*_sha, ipset_*, bgp_*,
#   route64_*, vxlan41913                 verification only

P8B_ROOT=${P8B_ROOT:-}
P8B_TEST_MODE=${P8B_TEST_MODE:-0}

p8b_current() {
    local type=$1 key=$2
    case "$type" in
        rps)
            cat "${P8B_ROOT}/sys/class/net/$key/queues/rx-0/rps_cpus" 2>/dev/null
            ;;
        rps_flow)
            cat "${P8B_ROOT}/sys/class/net/$key/queues/rx-0/rps_flow_cnt" 2>/dev/null
            ;;
        xps)
            cat "${P8B_ROOT}/sys/class/net/$key/queues/tx-0/xps_cpus" 2>/dev/null
            ;;
        sysctl)
            if [ -n "$P8B_ROOT" ]; then
                cat "$P8B_ROOT/proc/sys/$(printf '%s' "$key" | tr '.' '/')" 2>/dev/null
            else
                sysctl -n "$key" 2>/dev/null
            fi
            ;;
        irq_smp)
            cat "${P8B_ROOT}/proc/irq/$key/smp_affinity" 2>/dev/null
            ;;
        irq_smp_list)
            cat "${P8B_ROOT}/proc/irq/$key/smp_affinity_list" 2>/dev/null
            ;;
        irq_effective)
            cat "${P8B_ROOT}/proc/irq/$key/effective_affinity" 2>/dev/null
            ;;
        config_sha256)
            sha256sum "${P8B_ROOT}/config/config.boot" 2>/dev/null | awk '{print $1}'
            ;;
        hw_nat)
            cat "${P8B_ROOT}/proc/mt7621/hw_nat" 2>/dev/null
            ;;
        offload_hwnat)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf 'test'
                return 0
            fi
            /usr/sbin/ubnt-adk show-offload 2>/dev/null \
                | grep -c 'HWNAT offload module: loaded'
            ;;
        offload_ipsec)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf 'test'
                return 0
            fi
            /usr/sbin/ubnt-adk show-offload 2>/dev/null \
                | grep -c 'IPSec offload module: loaded'
            ;;
        firewall4_sha)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf 'test'
                return 0
            fi
            iptables-save 2>/dev/null | grep '^-A' | sha256sum | awk '{print $1}'
            ;;
        firewall6_sha)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf 'test'
                return 0
            fi
            ip6tables-save 2>/dev/null | grep '^-A' | sha256sum | awk '{print $1}'
            ;;
        ipset_count)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf '0'
                return 0
            fi
            ipset list -n 2>/dev/null | wc -l | tr -d ' '
            ;;
        ipset_sha)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf 'test'
                return 0
            fi
            ipset save 2>/dev/null | sha256sum | awk '{print $1}'
            ;;
        bgp_established)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf '0'
                return 0
            fi
            {
                /opt/vyatta/bin/vyatta-op-cmd-wrapper show ip bgp summary 2>/dev/null
                /opt/vyatta/bin/vyatta-op-cmd-wrapper show ipv6 bgp summary 2>/dev/null
            } | grep -c 'Established'
            ;;
        route64_rules_sha)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf 'test'
                return 0
            fi
            ip -6 rule 2>/dev/null | sha256sum | awk '{print $1}'
            ;;
        route64_v6_routes)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf '0'
                return 0
            fi
            ip -6 route show table 41913 2>/dev/null | wc -l | tr -d ' '
            ;;
        route64_v4_routes)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf '0'
                return 0
            fi
            ip route show table 41913 2>/dev/null | wc -l | tr -d ' '
            ;;
        vxlan41913)
            if [ "$P8B_TEST_MODE" = "1" ]; then
                printf 'up'
                return 0
            fi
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
            printf '%s\n' "$value" >"${P8B_ROOT}/sys/class/net/$key/queues/rx-0/rps_cpus"
            ;;
        rps_flow)
            printf '%s\n' "$value" >"${P8B_ROOT}/sys/class/net/$key/queues/rx-0/rps_flow_cnt"
            ;;
        xps)
            printf '%s\n' "$value" >"${P8B_ROOT}/sys/class/net/$key/queues/tx-0/xps_cpus"
            ;;
        sysctl)
            if [ -n "$P8B_ROOT" ]; then
                printf '%s\n' "$value" >"$P8B_ROOT/proc/sys/$(printf '%s' "$key" | tr '.' '/')"
            else
                printf '%s\n' "$value" >"/proc/sys/$(printf '%s' "$key" | tr '.' '/')"
            fi
            ;;
        irq_smp)
            printf '%s\n' "$value" >"${P8B_ROOT}/proc/irq/$key/smp_affinity"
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
