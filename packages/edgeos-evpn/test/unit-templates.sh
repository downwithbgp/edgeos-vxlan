#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034,SC2016
# Template, unit and operational-command contract tests.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-templates
PKG="$EVPN_TEST_ROOT/packages/edgeos-evpn"
TPL="$PKG/templates/protocols/evpn"
OP="$PKG/templates-op/show/evpn"

expect_ok "instance template exists" test -f "$TPL/node.def"
expect_ok "instance template has the single end hook" grep -qx \
    'end: /opt/edgeos-evpn/libexec/evpn-reconcile end "$COMMIT_ACTION" "$VAR(@)"' "$TPL/node.def"
expect_ok "no child template declares another end hook" bash -c \
    "! grep -R -l '^end:' '$TPL/node.tag' 2>/dev/null"
expect_ok "instance tag is constrained to evpnN" grep -q 'pattern \$VAR(@) "\^evpn\[0-9\]{1,9}\$"' "$TPL/node.def"

for node in \
    node.tag/vtep/underlay-interface \
    node.tag/vtep/local-address \
    node.tag/bgp/local-as \
    node.tag/bgp/router-id \
    node.tag/bgp/neighbor \
    node.tag/bgp/neighbor/node.tag/remote-as \
    node.tag/vni \
    node.tag/vni/node.tag/mtu \
    node.tag/vni/node.tag/route-distinguisher \
    node.tag/vni/node.tag/route-target/import \
    node.tag/vni/node.tag/route-target/export \
    node.tag/vni/node.tag/tenant/bridge; do
    expect_ok "template node $node exists" test -f "$TPL/$node/node.def"
done

expect_ok "VNI tag is range checked" grep -q '16777215' "$TPL/node.tag/vni/node.def"
expect_ok "MTU is range checked" grep -q '1280' "$TPL/node.tag/vni/node.tag/mtu/node.def"
expect_ok "RD/RT values are shell-safe patterns" bash -c \
    "grep -q 'pattern \\\$VAR(@) \"\\^\\[0-9A-Fa-f:\\.\\]+\\$\"' '$TPL/node.tag/vni/node.tag/route-distinguisher/node.def'"
expect_ok "route-target leaves are repeatable" grep -qx 'multi:' "$TPL/node.tag/vni/node.tag/route-target/import/node.def"
expect_ok "no unsupported L3VNI/IRB/type-5/multihoming template" bash -c \
    "! grep -R -i -E 'l3vni|irb|type.?5|multihoming|ethernet.?segment|single.?vxlan' '$TPL'"

for op in status vni mac routes resources reconciliation; do
    expect_ok "op template $op exists" test -f "$OP/$op/node.def"
done
expect_ok "op BGP summary template exists" test -f "$OP/bgp/summary/node.def"
expect_ok "op templates invoke only the fixed wrapper" bash -c \
    "! grep -R -h '^run:' '$OP' | grep -v '/opt/edgeos-evpn/sbin/evpn-show'"
expect_ok "op VNI tag uses the fixed allowed helper" grep -q \
    'allowed: /opt/edgeos-evpn/sbin/evpn-show --list-vnis' "$OP/vni/node.tag/node.def"

expect_ok "instance unit uses the runtime hold helper" grep -q \
    'edgeos-frr-runtime-hold' "$PKG/units/edgeos-evpn@.service"
expect_ok "instance unit pins the runtime version" grep -q \
    '10.7.1+edgeos3.0.1.e50-1' "$PKG/units/edgeos-evpn@.service"
expect_ok "instance unit pins the target profile" grep -q \
    'er-x-edgeos3.0.1-4.14.54-UBNT-mipsel' "$PKG/units/edgeos-evpn@.service"
expect_ok "instance unit does not use NetworkNamespacePath" bash -c \
    "! grep -q NetworkNamespacePath '$PKG/units/edgeos-evpn@.service'"
expect_ok "watchdog spawn closes the inherited instance lock" awk '
    /setsid .*evpn-watchdog/ { inside = 1 }
    inside && /9>&-/ { found = 1 }
    inside && /&$/ { exit }
    END { exit(found ? 0 : 1) }
' "$PKG/src/evpn-common.sh"
expect_ok "guard unit is PartOf the instance" grep -q \
    'PartOf=edgeos-evpn@%i.service' "$PKG/units/edgeos-evpn-guard@.service"
expect_ok "all packaged scripts are executable" bash -c \
    "for f in '$PKG'/src/*; do [ -x \"\$f\" ] || exit 1; done"

expect_ok "vtysh wrapper rejects an arbitrary command" bash -c \
    "grep -q 'unsupported query' '$PKG/src/evpn-vtysh' && grep -q 'evpn_die' '$PKG/src/evpn-vtysh'"
expect_ok "op wrapper has a fixed command case" grep -q \
    'unsupported show evpn command' "$PKG/src/evpn-show"

# --list-vnis reads only the canonical desired file.
case_dir="$EVPN_TEST_TMP/op"
mkdir -p "$case_dir/state/evpn0"
cat >"$case_dir/state/evpn0/desired" <<'EOF'
vni.5001.mtu=1430
vni.5002.mtu=1430
EOF
expect_ok "op --list-vnis lists configured VNIs" bash -c \
    "EVPN_STATE_ROOT='$case_dir/state' EVPN_TEST_MODE=1 '$PKG/src/evpn-show' --list-vnis | grep -qx 5002"

finish
