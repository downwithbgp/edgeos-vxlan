#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034,SC2016
#
# Native EdgeOS template compatibility.
#
# The static checks guard the vendor grammar and the shipped field
# conventions.  When EVPN_VENDOR_ROOTFS points at a retained EdgeOS 3.0.1
# rootfs, the actual vendor check_tmpl and the actual operational wrapper are
# executed against the package tree.  A static result is never reported as
# vendor-parser evidence.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-native-templates
PKG="$EVPN_TEST_ROOT/packages/edgeos-evpn"
CFG="$PKG/templates/protocols/evpn"
OP="$PKG/templates-op/show/evpn"
VENDOR_ROOTFS=${EVPN_VENDOR_ROOTFS:-}
QEMU=${EVPN_QEMU_MIPSEL:-qemu-mipsel-static}

config_files() { find "$CFG" -name node.def -print | sort; }
op_files() { find "$OP" -name node.def -print | sort; }

config_fields_known() {
    local f=$1 line field
    while IFS= read -r line; do
        field=${line%%:*}
        case "$field" in
            help | type | tag | multi | priority | syntax | commit | end | \
                val_help | default | allowed | enumeration | comp_help | \
                create | update | delete | begin | activate) ;;
            *)
                printf 'unknown config field %s in %s\n' "$field" "$f" >&2
                return 1
                ;;
        esac
    done < <(grep -hE '^[a-z_]+:' "$f")
}

op_fields_known() {
    local f=$1 line field
    while IFS= read -r line; do
        field=${line%%:*}
        case "$field" in
            help | run | allowed) ;;
            *)
                printf 'unknown operational field %s in %s\n' "$field" "$f" >&2
                return 1
                ;;
        esac
    done < <(grep -hE '^[a-z_]+:' "$f")
}

supported_config_types() {
    local t
    while IFS= read -r t; do
        case "$t" in
            txt | u32 | ipv4 | ipv4net | ipv6 | ipv6net | bool | macaddr) ;;
            *) printf 'unsupported type %s\n' "$t" >&2; return 1 ;;
        esac
    done < <(grep -Rh '^type:' "$CFG" | sed 's/^type:[[:space:]]*//' | sort -u)
}

# ------------------------------------------------------------ static checks

expect_ok "all 22 configuration templates are shipped" \
    test "$(config_files | wc -l)" -eq 22
expect_ok "all 12 operational templates are shipped" \
    test "$(op_files | wc -l)" -eq 12
expect_ok "the bgp intermediate operational node is shipped" \
    test -f "$OP/bgp/node.def"
expect_ok "no template declares the unsupported type empty" bash -c \
    "! grep -R -q '^type: empty' '$CFG'"
expect_ok "only vendor-supported configuration types are used" \
    supported_config_types
expect_ok "disable is a bare vendor flag node" bash -c \
    "! grep -q '^type:' '$CFG/node.tag/disable/node.def' && grep -q '^help:' '$CFG/node.tag/disable/node.def'"
expect_ok "route-reflector-client is a bare vendor flag node" bash -c \
    "! grep -q '^type:' '$CFG/node.tag/bgp/neighbor/node.tag/route-reflector-client/node.def' && grep -q '^help:' '$CFG/node.tag/bgp/neighbor/node.tag/route-reflector-client/node.def'"

while IFS= read -r f; do
    expect_ok "configuration fields are vendor-known: ${f#"$CFG/"}" \
        config_fields_known "$f"
done < <(config_files)

while IFS= read -r f; do
    expect_ok "operational fields are vendor-known: ${f#"$OP/"}" \
        op_fields_known "$f"
    expect_ok "operational template has help: ${f#"$OP/"}" \
        grep -q '^help:' "$f"
done < <(op_files)

expect_ok "operational templates do not use configuration VAR syntax" bash -c \
    "! grep -R -q '\$VAR' '$OP'"
expect_ok "show evpn vni passes the tagged VNI positionally" grep -qx \
    'run: /opt/edgeos-evpn/sbin/evpn-show vni "$4"' \
    "$OP/vni/node.tag/node.def"
expect_ok "show evpn mac vni passes the tagged VNI positionally" grep -qx \
    'run: /opt/edgeos-evpn/sbin/evpn-show mac "$5"' \
    "$OP/mac/vni/node.tag/node.def"
expect_ok "operational commands invoke only the fixed evpn-show wrapper" bash -c \
    "! grep -R -h '^run:' '$OP' | grep -v '/opt/edgeos-evpn/sbin/evpn-show'"

# ------------------------------------------- optional actual vendor parser

vendor_ready=0
if [ -z "$VENDOR_ROOTFS" ]; then
    echo "SKIP: EVPN_VENDOR_ROOTFS is not set; the actual vendor check_tmpl was not executed."
elif [ ! -x "$VENDOR_ROOTFS/opt/vyatta/sbin/check_tmpl" ]; then
    echo "SKIP: $VENDOR_ROOTFS does not contain opt/vyatta/sbin/check_tmpl."
elif ! command -v "$QEMU" >/dev/null 2>&1; then
    echo "SKIP: $QEMU is not available; the actual vendor check_tmpl was not executed."
else
    vendor_ready=1
fi

check_vendor_tmpl() {
    "$QEMU" -L "$VENDOR_ROOTFS" \
        "$VENDOR_ROOTFS/opt/vyatta/sbin/check_tmpl" "$1" >/dev/null 2>&1
}

if [ "$vendor_ready" = 1 ]; then
    while IFS= read -r f; do
        expect_ok "vendor check_tmpl accepts ${f#"$CFG/"}" \
            check_vendor_tmpl "$f"
    done < <(config_files)

    native_tmp="$EVPN_TEST_TMP/native"
    mkdir -p "$native_tmp"
    printf 'type: empty\nhelp: rejected\n' >"$native_tmp/type-empty.def"
    expect_fail "vendor check_tmpl rejects type: empty" \
        check_vendor_tmpl "$native_tmp/type-empty.def"
    printf 'help: accepted bare flag\n' >"$native_tmp/bare-flag.def"
    expect_ok "vendor check_tmpl accepts a bare flag node" \
        check_vendor_tmpl "$native_tmp/bare-flag.def"
    printf 'type: bogus\nhelp: rejected\n' >"$native_tmp/bogus-type.def"
    expect_fail "vendor check_tmpl rejects an unknown type" \
        check_vendor_tmpl "$native_tmp/bogus-type.def"
    printf 'bogus-field: rejected\n' >"$native_tmp/bogus-field.def"
    expect_fail "vendor check_tmpl rejects an unknown field" \
        check_vendor_tmpl "$native_tmp/bogus-field.def"

    if [ -r "$VENDOR_ROOTFS/etc/bash_completion.d/vyatta-op-run" ]; then
        # shellcheck disable=SC1090
        . "$VENDOR_ROOTFS/etc/bash_completion.d/vyatta-op-run"
        _vyatta_op_last_comp_init='>>>>>>LASTCOMP<<<<<<'

        # _vyatta_op_set_completions lives in vyatta-op, not vyatta-op-run.
        # Extract just that vendor function so the file's absolute /etc
        # sources are not executed off-device.
        sed -n -e '/^_vyatta_op_set_node_path ()/,/^}/p' \
            -e '/^_vyatta_op_set_completions ()/,/^}/p' \
            "$VENDOR_ROOTFS/etc/bash_completion.d/vyatta-op" \
            >"$EVPN_TEST_TMP/op-completions.sh"
        # shellcheck disable=SC1090
        . "$EVPN_TEST_TMP/op-completions.sh"

        op_tree="$EVPN_TEST_TMP/op-tree"
        mkdir -p "$op_tree"
        cp -a "$PKG/templates-op/." "$op_tree/"
        cp "$VENDOR_ROOTFS/opt/vyatta/share/vyatta-op/templates/show/node.def" \
            "$op_tree/show/node.def"
        op_stub="$EVPN_TEST_TMP/op-stub.sh"
        cat >"$op_stub" <<'EOS'
#!/bin/bash
if [ "${1:-}" = --list-vnis ]; then
    echo 5101
    exit 0
fi
printf '%s\n' "$*" >"${STUB_LOG:?}"
EOS
        chmod +x "$op_stub"
        while IFS= read -r f; do
            sed -i "s#/opt/edgeos-evpn/sbin/evpn-show#$op_stub#g" "$f"
        done < <(grep -rl '/opt/edgeos-evpn/sbin/evpn-show' "$op_tree")

        export STUB_LOG="$EVPN_TEST_TMP/op-args.txt"
        vyatta_op_templates="$op_tree"
        : >"$STUB_LOG"
        _vyatta_op_run show evpn vni 5101 >/dev/null 2>&1
        expect_ok "vendor op wrapper passes the VNI argument" \
            grep -qx 'vni 5101' "$STUB_LOG"
        : >"$STUB_LOG"
        _vyatta_op_run show evpn mac vni 5101 >/dev/null 2>&1
        expect_ok "vendor op wrapper passes the MAC VNI argument" \
            grep -qx 'mac 5101' "$STUB_LOG"

        for spec in "status:status" "vni:vni" "mac:mac" \
            "bgp summary:bgp-summary" "routes:routes" \
            "resources:resources" "reconciliation:reconciliation"; do
            cmd=${spec%%:*}
            want=${spec#*:}
            : >"$STUB_LOG"
            # shellcheck disable=SC2086  # the bgp summary path is two words
            _vyatta_op_run show evpn $cmd >/dev/null 2>&1
            expect_ok "vendor op wrapper dispatches show evpn $cmd" \
                grep -qx "$want" "$STUB_LOG"
        done

        op_rc=0
        op_out=$(_vyatta_op_run show evpn bogus 2>&1) || op_rc=$?
        expect_ok "vendor op wrapper rejects an unsupported command path" \
            test "$op_rc" -ne 0
        expect_ok "unsupported command diagnostic is explicit" \
            grep -q 'Invalid command' <<<"$op_out"

        COMP_WORDS=(show evpn vni)
        COMP_CWORD=3
        _vyatta_op_set_node_path >/dev/null 2>&1 || true
        _vyatta_op_set_completions
        completions_include_5101() {
            local c
            for c in "${_vyatta_op_completions[@]:-}"; do
                [ "$c" = 5101 ] && return 0
            done
            return 1
        }
        expect_ok "vendor allowed: helper enumerates the VNI" \
            completions_include_5101
    else
        echo "SKIP: vendor operational wrapper is not present in the retained rootfs."
    fi

    echo "NOTE: check_tmpl validates template grammar; runtime value-expression"
    echo "NOTE: rejection is exercised by the product configuration tests, not"
    echo "NOTE: claimed here as vendor-parser evidence."
else
    echo "SKIP: actual vendor parser checks were not executed; static checks are not"
    echo "SKIP: represented as vendor-parser qualification."
fi

finish
