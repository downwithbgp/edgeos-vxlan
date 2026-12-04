#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Shared fixtures for edgeos-evpn off-device tests.  No root, no network, no
# real namespace or kernel device is touched.

set -u

EVPN_TEST_ROOT=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
EVPN_TEST_SRC="$EVPN_TEST_ROOT/packages/edgeos-evpn/src"
# shellcheck disable=SC1091
. "$EVPN_TEST_ROOT/packages/edgeos-evpn/test/gate-fixture.sh"
EVPN_TEST_TMP=$(mktemp -d "${TMPDIR:-/tmp}/evpn-unit.XXXXXX")
trap 'rm -rf "$EVPN_TEST_TMP"' EXIT
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() {
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n' "$1"
}
expect_ok() {
    local desc=$1
    shift
    if "$@"; then ok; else bad "$desc"; fi
}
expect_fail() {
    local desc=$1
    shift
    if "$@"; then bad "$desc (unexpected success)"; else ok; fi
}
finish() {
    printf '%s: pass=%s fail=%s\n' "${SUITE_NAME:-evpn-test}" "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

make_runtime() {
    local dir=$1 version profile
    version=${2:-10.7.1+edgeos3.0.1.e50-1}
    profile=${3:-er-x-edgeos3.0.1-4.14.54-UBNT-mipsel}
    mkdir -p "$dir/10.7.1/share" "$dir/10.7.1/bin" "$dir/10.7.1/lib" \
        "$dir/10.7.1/share/yang" "$dir/10.7.1/etc/frr"
    printf '#!/bin/sh\nexit 0\n' >"$dir/10.7.1/bin/bgpd"
    printf '#!/bin/sh\nexit 0\n' >"$dir/10.7.1/bin/zebra"
    chmod +x "$dir/10.7.1/bin/bgpd" "$dir/10.7.1/bin/zebra"
    cat >"$dir/10.7.1/share/edgeos-frr-runtime.manifest" <<EOF
runtime-format=1
package-version=$version
target-profile=$profile
build-identity=sha256:unit-test
payload-manifest-sha256=unit-test
frr-version=10.7.1
architecture=mipsel
isa=mips32r2
abi=o32
float-abi=fpxx
interpreter=/lib/ld.so.1
bin-dir=/usr/lib/edgeos-frr/10.7.1/bin
lib-dir=/usr/lib/edgeos-frr/10.7.1/lib
yang-dir=/usr/lib/edgeos-frr/10.7.1/share/yang
config-dir=/usr/lib/edgeos-frr/10.7.1/etc/frr
run-dir=/run/edgeos-frr
pathspace-run-dir=/run/edgeos-frr/frr
pathspace-libstate-dir=/run/edgeos-frr/lib/frr
daemons=mgmtd,zebra,bgpd
management-executables=vtysh,mgmtd
EOF
    ln -sfn 10.7.1 "$dir/current"
}

make_api() {
    local dir=$1 db=$2
    cat >"$dir/api" <<'EOF'
#!/bin/bash
DB=${EVPN_TEST_DB:?}
cmd=$1; shift
path=$(printf '%s ' "$@" | sed 's/ $//')
case "$cmd" in
    exists|existsEffective)
        awk -F'|' -v p="$path" 'index($1, p) == 1 { found=1 } END { exit(found ? 0 : 1) }' "$DB"
        ;;
    returnValue)
        awk -F'|' -v p="$path" '$1 == p { print $2; found=1; exit } END { if (!found) exit 1 }' "$DB"
        ;;
    returnValues)
        awk -F'|' -v p="$path" '
            $1 == p && $2 != "" {
                printf "%c%s%c ", 39, $2, 39; found=1
            }
            END { if (!found) exit 1; print "" }
        ' "$DB"
        ;;
    listNodes)
        awk -F'|' -v p="$path" '
            index($1, p " ") == 1 {
                rest = substr($1, length(p) + 2); split(rest, a, " ")
                if (a[1] != "" && !seen[a[1]]++) {
                    printf "%c%s%c ", 39, a[1], 39; found=1
                }
            }
            END { if (!found) exit 1; print "" }
        ' "$DB"
        ;;
    *) exit 2 ;;
esac
EOF
    chmod +x "$dir/api"
    cat >"$db" <<'EOF'
protocols evpn evpn0|
protocols evpn evpn0 vtep|
protocols evpn evpn0 vtep underlay-interface|eth1
protocols evpn evpn0 vtep local-address|2001:db8:10::1/64
protocols evpn evpn0 bgp|
protocols evpn evpn0 bgp local-as|65010
protocols evpn evpn0 bgp router-id|10.0.0.1
protocols evpn evpn0 bgp neighbor|
protocols evpn evpn0 bgp neighbor 2001:db8:10::2|
protocols evpn evpn0 bgp neighbor 2001:db8:10::2 remote-as|65010
protocols evpn evpn0 vni|
protocols evpn evpn0 vni 5001|
protocols evpn evpn0 vni 5001 mtu|1430
protocols evpn evpn0 vni 5001 route-distinguisher|65010:1
protocols evpn evpn0 vni 5001 route-target|
protocols evpn evpn0 vni 5001 route-target import|65010:5001
protocols evpn evpn0 vni 5001 route-target export|65010:5001
protocols evpn evpn0 vni 5001 tenant|
protocols evpn evpn0 vni 5001 tenant bridge|br5001
interfaces bridge br5001|
interfaces bridge br5001 mtu|1430
EOF
}

make_fake_ip() {
    local dir=$1
    cat >"$dir/ip" <<'EOF'
#!/bin/bash
case "$*" in
    "netns list") exit 0 ;;
    "-6 addr show")
        printf '%s\n' \
            '1: lo: <LOOPBACK,UP,LOWER_UP> mtu 65536' \
            '    inet6 ::1/128 scope host' \
            '2: eth1: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500' \
            '    inet6 2001:db8:10::a/64 scope global'
        exit 0 ;;
    "-6 route get 2001:db8:10::1")
        printf '%s\n' '2001:db8:10::1 from :: dev eth1 proto kernel src 2001:db8:10::a metric 256'
        exit 0 ;;
    "-n evpn0 addr show dev eth1")
        printf '%s\n' '2: eth1: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500' '    inet6 2001:db8:10::a/64 scope global'
        exit 0 ;;
    "-n evpn0 -6 addr show dev eth1")
        printf '%s\n' '2: eth1: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500' '    inet6 2001:db8:10::a/64 scope global'
        exit 0 ;;
    "-n evpn0 -6 route get 2001:db8:10::1")
        printf '%s\n' '2001:db8:10::1 from :: dev eth1 proto kernel src 2001:db8:10::a metric 256'
        exit 0 ;;
    "-j -d link show dev eth1")
        printf '%s\n' '[{"ifindex":2,"ifname":"eth1","mtu":1500,"link_type":"ether"}]'
        exit 0
        ;;
    "link show dev eth1") exit 0 ;;
    *) exit 1 ;;
esac
EOF
    chmod +x "$dir/ip"
}

evpn_test_env() {
    local dir=$1
    # Off-device tests do not qualify filesystem durability.  The production
    # atomic write keeps its sync; the test fixture makes sync a no-op so a
    # slow or busy CI filesystem cannot stall a test suite.
    mkdir -p "$dir/bin"
    printf '#!/bin/sh\nexit 0\n' >"$dir/bin/sync"
    chmod +x "$dir/bin/sync"
    PATH="$dir/bin:$PATH"
    export PATH
    export EVPN_TEST_MODE=1
    export EVPN_CLI_API="$dir/api"
    export EVPN_TEST_DB="$dir/db"
    export EVPN_IP="$dir/ip"
    export EVPN_ADDR="$EVPN_TEST_SRC/evpn-addr"
    export EVPN_LIBEXEC_DIR="$EVPN_TEST_SRC"
    export EVPN_SBIN_DIR="$EVPN_TEST_SRC"
    export EVPN_STATE_ROOT="$dir/state"
    export EVPN_NETNS_DIR="$dir/netns"
    export EVPN_RUNTIME_CURRENT="$dir/runtime/current"
    export EVPN_PACKAGE_VERSION_OVERRIDE=0.5.7+edgeos3.0.1.e50
    export EVPN_MTU_LIMIT=8024
    export EVPN_BRIDGE_GATE_FILE="$dir/gate"
    mkdir -p "$EVPN_STATE_ROOT" "$EVPN_NETNS_DIR"
}

write_gate() {
    write_test_gate "$@"
}
