#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# integration-evpn-rr.sh -- three-VTEP EVPN integration with an external
# native-reference route reflector.  The three sites use the product
# reconciler and generated FRR configuration; the RR is a test fixture.
#
# N6-R test double; not packaged-MIPS or hardware evidence.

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
Usage: integration-evpn-rr.sh --runtime-deb FILE [options]
Options: --runtime-deb FILE, --image REF, --evidence-dir DIR, -h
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

[ "${REQUIRE_NETNS_TEST:-0}" = 1 ] ||
    { printf 'SKIP: set REQUIRE_NETNS_TEST=1 to run the three-site RR integration\n'; exit 0; }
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
    { printf 'BLOCKED: runtime package SHA-256 mismatch\n'; exit 2; }
ok "qualified runtime artifact identity"

HOLD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/evpn-rr-hold.XXXXXX")
dpkg-deb --fsys-tarfile "$RUNTIME_DEB" |
    tar -x -C "$HOLD_DIR" ./usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold || exit 2
HOLD=$HOLD_DIR/usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold

SUBNET="2001:db8:99:$(printf '%x' $(( $$ % 65535 )))::/64"
NET=evpnrr-$$
NAMES="rr-a-$$ rr-b-$$ rr-c-$$ rr-rr-$$"
CLEANED=0
cleanup() {
    [ "$CLEANED" = 1 ] && return
    CLEANED=1
    for n in $NAMES; do docker rm -f "$n" >/dev/null 2>&1 || true; done
    docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM HUP
docker network create --ipv6 --subnet "$SUBNET" "$NET" >/dev/null ||
    { printf 'BLOCKED: cannot create the IPv6 lab network\n'; exit 2; }

docker run -d --name rr-rr-$$ --network "$NET" --privileged \
    --cap-add=NET_ADMIN --cap-add=SYS_ADMIN \
    -v "$ROOT:/workspace:ro" \
    "$IMAGE" bash /workspace/packages/edgeos-evpn/test/lab-rr.sh >/dev/null ||
    { printf 'FAIL: cannot start the RR\n'; exit 1; }

start_site() {
    local name=$1 site=$2 router=$3 vtep=$4 rd=$5 tenant=$6
    docker run -d --name "$name" --network "$NET" --privileged \
        --cap-add=NET_ADMIN --cap-add=SYS_ADMIN \
        -v "$ROOT:/workspace:ro" -v "$HOLD:/runtime-hold:ro" \
        -e SITE_NAME="$site" -e SITE_ROUTER_ID="$router" \
        -e SITE_VTEP="$vtep" -e SITE_PEER=2001:db8:10::254 \
        -e SITE_RD="$rd" -e SITE_TENANT_ADDR="$tenant" \
        "$IMAGE" bash /workspace/packages/edgeos-evpn/test/lab-site.sh >/dev/null
}
start_site rr-a-$$ A 10.0.0.1 2001:db8:10::1/64 65010:1 2001:db8:50::10/64 ||
    { printf 'FAIL: cannot start site A\n'; exit 1; }
start_site rr-b-$$ B 10.0.0.2 2001:db8:10::2/64 65010:2 2001:db8:50::20/64 ||
    { printf 'FAIL: cannot start site B\n'; exit 1; }
start_site rr-c-$$ C 10.0.0.3 2001:db8:10::3/64 65010:3 2001:db8:50::30/64 ||
    { printf 'FAIL: cannot start site C\n'; exit 1; }
ok "external RR and three site containers started"

site_vty() {
    local name=$1 cmd=$2
    docker exec "$name" sh -c \
        "ip netns exec evpn0 /usr/lib/edgeos-frr/current/bin/vtysh -N evpn0 --config_dir /tmp/lab/state/evpn0/frr -c '$cmd'" 2>/dev/null
}
rr_vty() {
    docker exec rr-rr-$$ sh -c \
        "/opt/frr-ref/bin/vtysh -N rr --config_dir /tmp/rr -c '$1'" 2>/dev/null
}

wait_apply() {
    local name=$1 rc=
    for _ in $(seq 1 120); do
        rc=$(docker exec "$name" sh -c 'cat /tmp/lab/apply.rc 2>/dev/null' 2>/dev/null || true)
        [ -n "$rc" ] && break
        sleep 1
    done
    [ "$rc" = 0 ]
}
for n in rr-a-$$ rr-b-$$ rr-c-$$; do
    wait_apply "$n" || { printf 'FAIL: site %s apply failed\n' "$n"; exit 1; }
done
ok "all three reconcilers committed"

for n in rr-a-$$ rr-b-$$ rr-c-$$; do
    docker exec "$n" sh -c \
        '/tmp/lab/apply > /tmp/lab/apply2.log 2>&1; echo $? > /tmp/lab/apply2.rc' ||
        true
    rc=$(docker exec "$n" sh -c 'cat /tmp/lab/apply2.rc 2>/dev/null' 2>/dev/null || true)
    if [ "$rc" = 0 ]; then
        ok "$n second apply acquired the instance lock"
    else
        bad "$n second apply failed (rc=${rc:-missing})"
        docker exec "$n" sh -c 'tail -20 /tmp/lab/apply2.log 2>/dev/null' >&2 || true
    fi
done

wait_bgp() {
    local out peers
    for _ in $(seq 1 90); do
        out=$(rr_vty 'show bgp l2vpn evpn summary json')
        peers=$(printf '%s' "$out" | /usr/bin/perl "$ROOT/packages/edgeos-evpn/src/evpn-addr" json-bgp-summary 2>/dev/null || true)
        case "$peers" in
            *peers=3*) case "$peers" in *established=3*) return 0 ;; esac ;;
        esac
        sleep 1
    done
    return 1
}
if wait_bgp; then
    ok "RR has three established EVPN sessions"
else
    bad "RR did not establish all three EVPN sessions"
    rr_vty 'show bgp l2vpn evpn summary' >&2 || true
fi

for n in rr-a-$$ rr-b-$$ rr-c-$$; do
    vni=$(site_vty "$n" 'show evpn vni 5001')
    if grep -q '5001' <<<"$vni"; then ok "$n reports VNI 5001"; else bad "$n missing VNI 5001"; fi
    count=$(grep -c '2001:db8:10::' <<<"$vni" || true)
    if [ "$count" -ge 2 ]; then
        ok "$n reports multiple remote VTEPs"
    else
        note "$n remote VTEP count is $count"
    fi
done

# The auxiliary IPv6 unicast AF must be absent from every shipped config and
# from the RR fixture, and must not appear in the negotiated capabilities or
# the namespace IPv6 routing table.
af_absent_site() {
    local name=$1 config summary neighbor routes
    config=$(docker exec "$name" sh -c \
        'cat /tmp/lab/state/evpn0/frr/bgpd.conf' 2>/dev/null || true)
    if grep -q 'address-family ipv6 unicast' <<<"$config"; then
        bad "$name generated an IPv6 unicast address family"
    else
        ok "$name generated no IPv6 unicast address family"
    fi
    summary=$(site_vty "$name" 'show bgp ipv6 unicast summary')
    if grep -q 'No BGP neighbors found' <<<"$summary"; then
        ok "$name has no IPv6 unicast BGP neighbor"
    else
        bad "$name has an IPv6 unicast BGP neighbor"
    fi
    neighbor=$(site_vty "$name" 'show bgp neighbor 2001:db8:10::254 json')
    if grep -Eq '"addressFamiliesByPeer"[[:space:]]*:[[:space:]]*"none"' <<<"$neighbor" &&
        ! grep -q '"ipv6Unicast"' <<<"$neighbor"; then
        ok "$name negotiated only L2VPN EVPN with the RR"
    else
        bad "$name negotiated an unexpected address family with the RR"
    fi
    routes=$(docker exec "$name" sh -c \
        'ip netns exec evpn0 ip -6 route show' 2>/dev/null || true)
    if grep -q 'proto bgp' <<<"$routes"; then
        bad "$name has an IPv6 BGP-learned route"
    else
        ok "$name has no IPv6 BGP-learned route"
    fi
}
for n in rr-a-$$ rr-b-$$ rr-c-$$; do
    af_absent_site "$n"
done

rr_config=$(docker exec rr-rr-$$ sh -c 'cat /tmp/rr/bgpd.conf' 2>/dev/null || true)
if grep -q 'address-family ipv6 unicast' <<<"$rr_config"; then
    bad "RR fixture generated an IPv6 unicast address family"
else
    ok "RR fixture generated no IPv6 unicast address family"
fi
rr_summary=$(rr_vty 'show bgp ipv6 unicast summary')
if grep -q 'No BGP neighbors found' <<<"$rr_summary"; then
    ok "RR has no IPv6 unicast BGP neighbor"
else
    bad "RR has an IPv6 unicast BGP neighbor"
fi
rr_neighbor=$(rr_vty 'show bgp neighbor 2001:db8:10::1 json')
if grep -Eq '"addressFamiliesByPeer"[[:space:]]*:[[:space:]]*"none"' <<<"$rr_neighbor" &&
    ! grep -q '"ipv6Unicast"' <<<"$rr_neighbor"; then
    ok "RR negotiated only L2VPN EVPN with site A"
else
    bad "RR negotiated an unexpected address family with site A"
fi

sleep 5
ping_pair() {
    local name=$1 dst=$2 label=$3
    local out
    out=$(docker exec "$name" ip netns exec tenant ping6 -c 5 -W 2 "$dst" 2>&1)
    if grep -q ' 0% packet loss' <<<"$out"; then ok "$label"; else bad "$label"; fi
}
ping_pair rr-a-$$ 2001:db8:50::20 "tenant A -> tenant B via RR"
ping_pair rr-a-$$ 2001:db8:50::30 "tenant A -> tenant C via RR"
ping_pair rr-b-$$ 2001:db8:50::30 "tenant B -> tenant C via RR"

if [ -n "$EVIDENCE_DIR" ]; then
    {
        printf 'topology=three-site-external-rr-native-reference\n'
        printf 'runtime_sha256=%s\n' "$actual_sha"
        printf 'rr=2001:db8:10::254 vteps=2001:db8:10::1,::2,::3 vni=5001 rt=65010:5001\n'
    } >"$EVIDENCE_DIR/topology.txt"
    rr_vty 'show bgp l2vpn evpn summary json' >"$EVIDENCE_DIR/rr-bgp-summary.json" 2>/dev/null || true
    rr_vty 'show bgp l2vpn evpn' >"$EVIDENCE_DIR/rr-routes.txt" 2>/dev/null || true
    for n in rr-a-$$ rr-b-$$ rr-c-$$; do
        site_vty "$n" 'show evpn vni 5001' >"$EVIDENCE_DIR/$n-vni.txt" 2>/dev/null || true
        site_vty "$n" 'show evpn mac vni 5001' >"$EVIDENCE_DIR/$n-mac.txt" 2>/dev/null || true
        site_vty "$n" 'show bgp l2vpn evpn' >"$EVIDENCE_DIR/$n-routes.txt" 2>/dev/null || true
        docker exec "$n" sh -c 'ip netns exec evpn0 bridge fdb show dev vxlan5001' \
            >"$EVIDENCE_DIR/$n-fdb.txt" 2>/dev/null || true
    done
    (
        cd "$EVIDENCE_DIR" || exit 1
        sha256sum -- * >SHA256SUMS 2>/dev/null || true
    )
fi
printf 'three-site RR integration: pass=%s fail=%s\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
