#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# integration-netns.sh -- two-site EVPN integration over isolated Linux
# namespaces/containers using a native reference FRR 10.7.1 build.
#
# This is an N6-R test double: the native FRR build is placed at the consumer
# contract paths, a fake dpkg-query/systemctl stand in for the target package
# and service managers, and the EdgeOS configuration API is a fixture.  It is
# not packaged-MIPS or hardware evidence.
#
# Usage:
#   REQUIRE_NETNS_TEST=1 integration-netns.sh \
#       --runtime-deb <qualified edgeos-frr-runtime .deb> \
#       [--image edgeos-evpn-native-frr:10.7.1] [--evidence-dir DIR]

set -u

SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH='' cd -- "$SELF/../../.." && pwd)
EXPECT_SHA=a88bc35189b5f34be7ce7028bcafa76e67297b0de0068b92fb2adafb8ab6d1de
RUNTIME_DEB=${EVPN_RUNTIME_DEB:-}
IMAGE=${EVPN_NATIVE_FRR_IMAGE:-edgeos-evpn-native-frr:10.7.1}
EVIDENCE_DIR=
PASS=0
FAIL=0

usage() {
    cat >&2 <<'EOF'
Usage: integration-netns.sh --runtime-deb FILE [options]

Options:
  --runtime-deb FILE   Exact qualified edgeos-frr-runtime .deb
  --image REF          Native reference FRR image (default: edgeos-evpn-native-frr:10.7.1)
  --evidence-dir DIR   Directory for structured evidence
  -h, --help           Show this help
EOF
    exit 2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --runtime-deb) RUNTIME_DEB=$2; shift 2 ;;
        --image) IMAGE=$2; shift 2 ;;
        --evidence-dir) EVIDENCE_DIR=$2; shift 2 ;;
        -h|--help) usage ;;
        *) usage ;;
    esac
done

ok() { PASS=$((PASS + 1)); printf 'PASS: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; }
note() { printf 'NOTE: %s\n' "$1" >&2; }

if [ "${REQUIRE_NETNS_TEST:-0}" != 1 ]; then
    printf 'SKIP: set REQUIRE_NETNS_TEST=1 to run the privileged two-site EVPN integration\n'
    exit 0
fi
if [ -z "$RUNTIME_DEB" ] || [ ! -f "$RUNTIME_DEB" ]; then usage; fi
[ -n "$EVIDENCE_DIR" ] && mkdir -p "$EVIDENCE_DIR"

for cmd in docker dpkg-deb sha256sum tar mktemp; do
    command -v "$cmd" >/dev/null 2>&1 ||
        { printf 'BLOCKED: required command missing: %s\n' "$cmd"; exit 2; }
done
docker image inspect "$IMAGE" >/dev/null 2>&1 ||
    { printf 'BLOCKED: native reference image is missing: %s\n' "$IMAGE"; exit 2; }
docker info >/dev/null 2>&1 ||
    { printf 'BLOCKED: Docker is not available\n'; exit 2; }

actual_sha=$(sha256sum "$RUNTIME_DEB" | awk '{print $1}')
[ "$actual_sha" = "$EXPECT_SHA" ] ||
    { printf 'BLOCKED: runtime package SHA-256 %s != %s\n' "$actual_sha" "$EXPECT_SHA"; exit 2; }
ok "qualified runtime artifact identity $EXPECT_SHA"

HOLD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/evpn-hold.XXXXXX")
dpkg-deb --fsys-tarfile "$RUNTIME_DEB" |
    tar -x -C "$HOLD_DIR" ./usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold ||
    { printf 'BLOCKED: cannot extract the runtime hold helper\n'; exit 2; }
HOLD=$HOLD_DIR/usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold
[ -x "$HOLD" ] || { printf 'BLOCKED: runtime hold helper is missing\n'; exit 2; }

SUBNET="2001:db8:99:$(printf '%x' $(( $$ % 65535 )))::/64"
NET=evpnlab-$$
NAME_A=evpn-site-a-$$
NAME_B=evpn-site-b-$$
CLEANED=0
cleanup() {
    [ "$CLEANED" = 1 ] && return
    CLEANED=1
    docker rm -f "$NAME_A" "$NAME_B" >/dev/null 2>&1 || true
    docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM HUP

docker network create --ipv6 --subnet "$SUBNET" "$NET" >/dev/null ||
    { printf 'BLOCKED: cannot create the IPv6 lab network\n'; exit 2; }
docker pull "$IMAGE" >/dev/null 2>&1 || true

start_site() {
    local name=$1 site=$2 router=$3 vtep=$4 peer=$5 rd=$6 tenant=$7
    docker run -d --name "$name" --network "$NET" --privileged \
        --cap-add=NET_ADMIN --cap-add=SYS_ADMIN \
        -v "$ROOT:/workspace:ro" -v "$HOLD:/runtime-hold:ro" \
        -e SITE_NAME="$site" -e SITE_ROUTER_ID="$router" \
        -e SITE_VTEP="$vtep" -e SITE_PEER="$peer" -e SITE_RD="$rd" \
        -e SITE_TENANT_ADDR="$tenant" \
        "$IMAGE" bash /workspace/packages/edgeos-evpn/test/lab-site.sh >/dev/null ||
        return 1
    return 0
}

start_site "$NAME_A" A 10.0.0.1 2001:db8:10::1/64 2001:db8:10::2 65010:1 2001:db8:50::10/64 ||
    { printf 'FAIL: cannot start site A\n'; exit 1; }
start_site "$NAME_B" B 10.0.0.2 2001:db8:10::2/64 2001:db8:10::1 65010:2 2001:db8:50::20/64 ||
    { printf 'FAIL: cannot start site B\n'; exit 1; }
ok "two native-reference site containers started"

vty() {
    local name=$1 cmd=$2
    docker exec "$name" sh -c \
        "ip netns exec evpn0 /usr/lib/edgeos-frr/current/bin/vtysh -N evpn0 --config_dir /tmp/lab/state/evpn0/frr -c '$cmd'" 2>/dev/null
}

wait_apply() {
    local name=$1 rc=
    for _ in $(seq 1 120); do
        rc=$(docker exec "$name" sh -c 'cat /tmp/lab/apply.rc 2>/dev/null' 2>/dev/null || true)
        [ -n "$rc" ] && break
        sleep 1
    done
    [ -n "$rc" ] || return 1
    [ "$rc" = 0 ] || {
        docker exec "$name" sh -c 'cat /tmp/lab/apply.log 2>/dev/null' >&2 || true
        docker exec "$name" sh -c 'cat /tmp/lab/hold.log 2>/dev/null' >&2 || true
        return 1
    }
    return 0
}

wait_apply "$NAME_A" || { printf 'FAIL: site A apply did not succeed\n'; cleanup; exit 1; }
wait_apply "$NAME_B" || { printf 'FAIL: site B apply did not succeed\n'; cleanup; exit 1; }
ok "both reconcilers committed the owned topology"

# A second apply must acquire the instance lock.  A long-lived supervisor
# helper that inherited the reconciler's lock descriptor would fail here with
# a wrong-reason lock error; the production systemd path does not inherit it.
second_apply() {
    local name=$1 site=$2 rc
    docker exec "$name" sh -c \
        '/tmp/lab/apply > /tmp/lab/apply2.log 2>&1; echo $? > /tmp/lab/apply2.rc' ||
        true
    rc=$(docker exec "$name" sh -c 'cat /tmp/lab/apply2.rc 2>/dev/null' 2>/dev/null || true)
    if [ "$rc" = 0 ]; then
        ok "site $site second apply acquired the instance lock"
    else
        bad "site $site second apply failed (rc=${rc:-missing})"
        docker exec "$name" sh -c 'tail -20 /tmp/lab/apply2.log 2>/dev/null' >&2 || true
    fi
}
second_apply "$NAME_A" A
second_apply "$NAME_B" B

wait_bgp() {
    local out
    for _ in $(seq 1 90); do
        out=$(vty "$NAME_A" 'show bgp l2vpn evpn summary json')
        if printf '%s' "$out" | /usr/bin/perl "$ROOT/packages/edgeos-evpn/src/evpn-addr" json-bgp-summary 2>/dev/null |
            grep -q 'established=1'; then
            return 0
        fi
        sleep 1
    done
    return 1
}
if wait_bgp; then
    ok "IPv6 BGP EVPN session established"
else
    bad "IPv6 BGP EVPN session did not establish"
    vty "$NAME_A" 'show bgp l2vpn evpn summary' >&2 || true
fi

# The product must not generate or negotiate the auxiliary IPv6 unicast AF.
# Assert the config, the negotiated capability set, the AF summary and the
# namespace routing table; a config-only grep would not catch an implicit AF.
af_absent() {
    local site=$1 name=$2 peer=$3 config summary neighbor routes
    config=$(docker exec "$name" sh -c \
        'cat /tmp/lab/state/evpn0/frr/bgpd.conf' 2>/dev/null || true)
    if grep -q 'address-family ipv6 unicast' <<<"$config"; then
        bad "site $site generated an IPv6 unicast address family"
    else
        ok "site $site generated no IPv6 unicast address family"
    fi
    summary=$(vty "$name" 'show bgp ipv6 unicast summary')
    if grep -q 'No BGP neighbors found' <<<"$summary"; then
        ok "site $site has no IPv6 unicast BGP neighbor"
    else
        bad "site $site has an IPv6 unicast BGP neighbor"
    fi
    neighbor=$(vty "$name" "show bgp neighbor $peer json")
    if grep -Eq '"addressFamiliesByPeer"[[:space:]]*:[[:space:]]*"none"' <<<"$neighbor" &&
        ! grep -q '"ipv6Unicast"' <<<"$neighbor"; then
        ok "site $site negotiated only L2VPN EVPN with $peer"
    else
        bad "site $site negotiated an unexpected address family with $peer"
    fi
    routes=$(docker exec "$name" sh -c \
        'ip netns exec evpn0 ip -6 route show' 2>/dev/null || true)
    if grep -q 'proto bgp' <<<"$routes"; then
        bad "site $site has an IPv6 BGP-learned route"
    else
        ok "site $site has no IPv6 BGP-learned route"
    fi
}
af_absent A "$NAME_A" 2001:db8:10::2
af_absent B "$NAME_B" 2001:db8:10::1

for site in A B; do
    name=$([ "$site" = A ] && echo "$NAME_A" || echo "$NAME_B")
    vni_out=$(vty "$name" 'show evpn vni 5001')
    if grep -q '5001' <<<"$vni_out"; then
        ok "site $site reports VNI 5001"
    else
        bad "site $site does not report VNI 5001"
    fi
    if grep -Eqi 'remote vteps?[[:space:]]+1|remote vtep' <<<"$vni_out"; then
        ok "site $site reports a remote VTEP for VNI 5001"
    else
        note "site $site VNI output does not show a remote VTEP yet"
    fi
done

# Give zebra time to program remote type-2 FDB state, then check tenant
# forwarding.  The tenant hosts are real Linux namespaces with real veths.
sleep 5
PING_OUT=$(docker exec "$NAME_A" ip netns exec tenant ping6 -c 5 -W 2 2001:db8:50::20 2>&1)
if grep -q ' 0% packet loss' <<<"$PING_OUT"; then
    ok "tenant A -> tenant B IPv6 forwarding over EVPN"
else
    bad "tenant A -> tenant B IPv6 forwarding over EVPN"
fi

if [ -n "$EVIDENCE_DIR" ]; then
    {
        printf 'topology=two-site-native-reference\n'
        printf 'runtime_sha256=%s\n' "$actual_sha"
        printf 'site_a=2001:db8:10::1/64 site_b=2001:db8:10::2/64 vni=5001\n'
        printf 'tenant_a=2001:db8:50::10 tenant_b=2001:db8:50::20\n'
    } >"$EVIDENCE_DIR/topology.txt"
    for site in A B; do
        name=$([ "$site" = A ] && echo "$NAME_A" || echo "$NAME_B")
        vty "$name" 'show bgp l2vpn evpn summary json' >"$EVIDENCE_DIR/site-$site-bgp-summary.json" 2>/dev/null || true
        vty "$name" 'show evpn vni 5001' >"$EVIDENCE_DIR/site-$site-vni.txt" 2>/dev/null || true
        vty "$name" 'show evpn mac vni 5001' >"$EVIDENCE_DIR/site-$site-mac.txt" 2>/dev/null || true
        vty "$name" 'show bgp l2vpn evpn' >"$EVIDENCE_DIR/site-$site-routes.txt" 2>/dev/null || true
        docker exec "$name" sh -c \
            'ip netns exec evpn0 bridge fdb show dev vxlan5001' \
            >"$EVIDENCE_DIR/site-$site-fdb.txt" 2>/dev/null || true
    done
    printf '%s\n' "$PING_OUT" >"$EVIDENCE_DIR/tenant-ping.txt"
    (
        cd "$EVIDENCE_DIR" || exit 1
        sha256sum -- * >SHA256SUMS 2>/dev/null || true
    )
fi

printf 'two-site integration: pass=%s fail=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
