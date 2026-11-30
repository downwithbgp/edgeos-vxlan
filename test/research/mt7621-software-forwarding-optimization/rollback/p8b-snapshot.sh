#!/bin/bash
# Phase VIII-B read-only runtime snapshot.
#
# Usage: sudo ./p8b-snapshot.sh [output-file]
#
# The snapshot is the source of truth for exact restoration. It records every
# RPS/RFS/XPS queue value present, the net.core receive controls, the Ethernet
# IRQ affinity and production verification identities (config/firewall hashes,
# BGP established count, Route64 rule hash, HNAT/IPsec state). It makes no
# change and never calls the EdgeOS configuration system.
#
# `P8B_ROOT` and `P8B_TEST_MODE` are for the isolated off-device regression
# tests; they are empty/0 on the target. In test mode the production-only
# identity probes are omitted.

set -u
umask 077

DIR=${P8B_ROLLBACK_DIR:-/root.dev/p8b-rollback}
OUT=${1:-"$DIR/original-values.txt"}

[ -r "$DIR/p8b-lib.sh" ] || {
    printf '%s\n' "missing $DIR/p8b-lib.sh" >&2
    exit 1
}
# shellcheck disable=SC1091
# shellcheck source=p8b-lib.sh
. "$DIR/p8b-lib.sh"

mkdir -p "$DIR" 2>/dev/null || true
chmod 700 "$DIR" 2>/dev/null || true
tmp=$(mktemp "$DIR/.original-values.XXXXXX") || exit 1
trap 'rm -f "$tmp"' EXIT

{
    printf '# Phase VIII-B original runtime values\n'
    printf '# captured %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"

    for q in "${P8B_ROOT}/sys/class/net/"*/queues/rx-0/rps_cpus; do
        [ -f "$q" ] || continue
        iface=${q#"${P8B_ROOT}/sys/class/net/"}
        iface=${iface%%/*}
        printf 'rps\t%s\t%s\n' "$iface" "$(p8b_current rps "$iface")"
    done
    for q in "${P8B_ROOT}/sys/class/net/"*/queues/rx-0/rps_flow_cnt; do
        [ -f "$q" ] || continue
        iface=${q#"${P8B_ROOT}/sys/class/net/"}
        iface=${iface%%/*}
        printf 'rps_flow\t%s\t%s\n' "$iface" "$(p8b_current rps_flow "$iface")"
    done
    for q in "${P8B_ROOT}/sys/class/net/"*/queues/tx-0/xps_cpus; do
        [ -f "$q" ] || continue
        iface=${q#"${P8B_ROOT}/sys/class/net/"}
        iface=${iface%%/*}
        printf 'xps\t%s\t%s\n' "$iface" "$(p8b_current xps "$iface")"
    done

    for key in \
        net.core.netdev_budget \
        net.core.netdev_budget_usecs \
        net.core.netdev_max_backlog \
        net.core.rps_sock_flow_entries \
        net.core.dev_weight; do
        printf 'sysctl\t%s\t%s\n' "$key" "$(p8b_current sysctl "$key")"
    done

    irq=18
    printf 'irq_smp\t%s\t%s\n' "$irq" "$(p8b_current irq_smp "$irq")"
    printf 'irq_smp_list\t%s\t%s\n' "$irq" "$(p8b_current irq_smp_list "$irq")"
    printf 'irq_effective\t%s\t%s\n' "$irq" "$(p8b_current irq_effective "$irq")"

    printf 'config_sha256\t/config/config.boot\t%s\n' \
        "$(p8b_current config_sha256 /config/config.boot)"
    printf 'hw_nat\t/proc/mt7621/hw_nat\t%s\n' "$(p8b_current hw_nat /proc/mt7621/hw_nat)"

    if [ "$P8B_TEST_MODE" != "1" ]; then
        printf 'offload_hwnat\tmodule\t%s\n' "$(p8b_current offload_hwnat module)"
        printf 'offload_ipsec\tmodule\t%s\n' "$(p8b_current offload_ipsec module)"
        printf 'firewall4_sha\t-A\t%s\n' "$(p8b_current firewall4_sha -A)"
        printf 'firewall6_sha\t-A\t%s\n' "$(p8b_current firewall6_sha -A)"
        printf 'ipset_count\tipset\t%s\n' "$(p8b_current ipset_count ipset)"
        printf 'ipset_sha\tipset\t%s\n' "$(p8b_current ipset_sha ipset)"
        printf 'bgp_established\tall\t%s\n' "$(p8b_current bgp_established all)"
        printf 'route64_rules_sha\tip6-rule\t%s\n' \
            "$(p8b_current route64_rules_sha ip6-rule)"
        printf 'route64_v6_routes\t41913\t%s\n' "$(p8b_current route64_v6_routes 41913)"
        printf 'route64_v4_routes\t41913\t%s\n' "$(p8b_current route64_v4_routes 41913)"
        printf 'vxlan41913\tlink\t%s\n' "$(p8b_current vxlan41913 link)"
    fi
} >"$tmp"

mv "$tmp" "$OUT"
chmod 600 "$OUT"
sha256sum "$OUT"
