#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC2015
#
# integration-multivni.sh -- two-site, two-VNI native-reference EVPN
# qualification: distinct tenant bridges/RTs, VNI isolation, individual VNI
# removal, VTEP withdrawal/recovery and dynamic FDB cleanup.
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
BLOCKED=0

usage() {
    cat >&2 <<'EOF'
Usage: integration-multivni.sh --runtime-deb FILE [options]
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
blocked() { BLOCKED=$((BLOCKED + 1)); printf 'BLOCKED: %s\n' "$1"; }
note() { printf 'NOTE: %s\n' "$1" >&2; }

[ "${REQUIRE_NETNS_TEST:-0}" = 1 ] ||
    { printf 'SKIP: set REQUIRE_NETNS_TEST=1 to run multi-VNI integration\n'; exit 0; }
if [ -z "$RUNTIME_DEB" ] || [ ! -f "$RUNTIME_DEB" ]; then usage; fi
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
[ -n "$EVIDENCE_DIR" ] && mkdir -p "$EVIDENCE_DIR"

HOLD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/evpn-mvni-hold.XXXXXX")
dpkg-deb --fsys-tarfile "$RUNTIME_DEB" |
    tar -x -C "$HOLD_DIR" ./usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold ||
    { printf 'BLOCKED: cannot extract the runtime hold helper\n'; exit 2; }
HOLD=$HOLD_DIR/usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold
[ -x "$HOLD" ] || { printf 'BLOCKED: runtime hold helper is missing\n'; exit 2; }

SUBNET="2001:db8:9e:$(printf '%x' $(( $$ % 65535 )))::/64"
NET=evpn-mvni-$$
A=evpn-mvni-a-$$
B=evpn-mvni-b-$$
CLEANED=0
cleanup() {
    [ "$CLEANED" = 1 ] && return
    CLEANED=1
    docker rm -f "$A" "$B" >/dev/null 2>&1 || true
    docker network rm "$NET" >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM HUP
docker network create --ipv6 --subnet "$SUBNET" "$NET" >/dev/null ||
    { printf 'BLOCKED: cannot create the IPv6 lab network\n'; exit 2; }

start_site() {
    local name=$1 site=$2 router=$3 vtep=$4 peer=$5 rd1=$6 rd2=$7 t1=$8 t2=$9
    docker run -d --name "$name" --network "$NET" --privileged \
        --cap-add=NET_ADMIN --cap-add=SYS_ADMIN \
        -v "$ROOT:/workspace:ro" -v "$HOLD:/runtime-hold:ro" \
        -e SITE_NAME="$site" -e SITE_ROUTER_ID="$router" \
        -e SITE_VTEP="$vtep" -e SITE_PEER="$peer" \
        -e SITE_VNI=5001 -e SITE_VNI2=5002 \
        -e SITE_RD="$rd1" -e SITE_RD2="$rd2" \
        -e SITE_RT=65010:5001 -e SITE_RT2=65010:5002 \
        -e SITE_TENANT_ADDR="$t1" -e SITE_TENANT2_ADDR="$t2" \
        "$IMAGE" bash /workspace/packages/edgeos-evpn/test/lab-site.sh >/dev/null
}

wait_apply() {
    local name=$1 rc=
    for _ in $(seq 1 150); do
        rc=$(docker exec "$name" sh -c 'cat /tmp/lab/apply.rc 2>/dev/null' 2>/dev/null || true)
        [ -n "$rc" ] && break
        sleep 1
    done
    [ "$rc" = 0 ]
}
run_apply() {
    local name=$1
    docker exec "$name" sh -c \
        'rm -f /tmp/lab/apply.rc; /tmp/lab/apply > /tmp/lab/apply2.log 2>&1; echo $? > /tmp/lab/apply.rc' \
        >/dev/null 2>&1 || true
    wait_apply "$name"
}

vty() {
    local name=$1 cmd=$2
    docker exec "$name" sh -c \
        "ip netns exec evpn0 /usr/lib/edgeos-frr/current/bin/vtysh -N evpn0 --config_dir /tmp/lab/state/evpn0/frr -c '$cmd'" 2>/dev/null
}
vty_multi() {
    local name=$1
    shift
    local args='' c
    for c in "$@"; do args="$args -c '$c'"; done
    docker exec "$name" sh -c \
        "ip netns exec evpn0 /usr/lib/edgeos-frr/current/bin/vtysh -N evpn0 --config_dir /tmp/lab/state/evpn0/frr $args" 2>/dev/null
}

wait_bgp() {
    local name=$1 out
    for _ in $(seq 1 120); do
        out=$(vty "$name" 'show bgp l2vpn evpn summary json')
        if printf '%s' "$out" | /usr/bin/perl "$ROOT/packages/edgeos-evpn/src/evpn-addr" json-bgp-summary 2>/dev/null |
            grep -q 'established=1'; then
            return 0
        fi
        sleep 1
    done
    return 1
}
wait_bgp_down() {
    local name=$1 out
    for _ in $(seq 1 120); do
        out=$(vty "$name" 'show bgp l2vpn evpn summary json')
        if printf '%s' "$out" | /usr/bin/perl "$ROOT/packages/edgeos-evpn/src/evpn-addr" json-bgp-summary 2>/dev/null |
            grep -q 'established=0'; then
            return 0
        fi
        sleep 1
    done
    return 1
}

# A VNI is present only when FRR reports it.  The negative answer is the
# message "% VNI <n> does not exist", which itself contains the number, so the
# check must match the report format instead of grepping for the identifier.
# FRR prints a table row for the full list and a "VNI: <n>" detail block for a
# single VNI.
vni_present() {
    local out
    out=$(vty "$1" "show evpn vni $2" 2>/dev/null) || return 1
    case "$out" in
        "" | *"does not exist"*) return 1 ;;
    esac
    printf '%s\n' "$out" | awk -v v="$2" '
        $1 == v { found = 1 }
        $1 == "VNI:" && $2 == v { found = 1 }
        END { exit(found ? 0 : 1) }'
}
vni_absent() { ! vni_present "$1" "$2"; }
evpn_mac_has() { vty "$1" "show evpn mac vni $2" | grep -qi "$3"; }
evpn_mac_no() { ! evpn_mac_has "$1" "$2" "$3"; }
fdb_has() {
    docker exec "$1" sh -c "ip netns exec evpn0 bridge fdb show dev vxlan$2" 2>/dev/null |
        grep -qi "$3"
}
fdb_no() { ! fdb_has "$1" "$2" "$3"; }

state_get() {
    docker exec "$1" sh -c "sed -n 's/^$2=//p' /tmp/lab/state/evpn0/state 2>/dev/null" 2>/dev/null || true
}

mac_of() {
    docker exec "$1" sh -c "ip netns exec $2 ip -o link show dev $3" 2>/dev/null |
        awk '{ for (i = 1; i <= NF; i++) if ($i == "link/ether") print $(i + 1) }'
}
tenant_ping() {
    local name=$1 ns=$2 dst=$3 count=${4:-5}
    docker exec "$name" ip netns exec "$ns" ping6 -c "$count" -W 1 "$dst" 2>&1
}

start_site "$A" A 10.0.0.1 2001:db8:10::1/64 2001:db8:10::2 \
    65010:11 65010:12 2001:db8:50::10/64 2001:db8:60::10/64 ||
    { printf 'FAIL: cannot start site A\n'; exit 1; }
start_site "$B" B 10.0.0.2 2001:db8:10::2/64 2001:db8:10::1 \
    65010:21 65010:22 2001:db8:50::20/64 2001:db8:60::20/64 ||
    { printf 'FAIL: cannot start site B\n'; exit 1; }
ok "two multi-VNI native-reference site containers started"

wait_apply "$A" || { bad "site A apply failed"; exit 1; }
wait_apply "$B" || { bad "site B apply failed"; exit 1; }
ok "both reconcilers committed the two-VNI topology"

wait_bgp "$A" && wait_bgp "$B" && ok "BGP EVPN sessions established on both sites" ||
    bad "BGP EVPN session establishment failed"

for vni in 5001 5002; do
    vni_present "$A" "$vni" && ok "site A reports VNI $vni" || bad "site A missing VNI $vni"
    vni_present "$B" "$vni" && ok "site B reports VNI $vni" || bad "site B missing VNI $vni"
done

a1=$(mac_of "$A" tenant tap)
a2=$(mac_of "$A" tenant2 tap2)
b1=$(mac_of "$B" tenant tap)
b2=$(mac_of "$B" tenant2 tap2)
if [ -n "$a1" ] && [ -n "$a2" ] && [ -n "$b1" ] && [ -n "$b2" ]; then
    ok "tenant interface MACs captured for both VNIs"
else
    bad "tenant interface MAC capture failed"
fi

evpn_mac_has "$A" 5001 "$b1" && ok "VNI 5001 carries the remote tenant-1 MAC" ||
    bad "VNI 5001 missing the remote tenant-1 MAC"
evpn_mac_has "$A" 5002 "$b2" && ok "VNI 5002 carries the remote tenant-2 MAC" ||
    bad "VNI 5002 missing the remote tenant-2 MAC"
evpn_mac_no "$A" 5001 "$b2" && ok "VNI 5001 does not carry the tenant-2 MAC" ||
    bad "VNI 5001 contains a cross-VNI tenant-2 MAC"
evpn_mac_no "$A" 5002 "$b1" && ok "VNI 5002 does not carry the tenant-1 MAC" ||
    bad "VNI 5002 contains a cross-VNI tenant-1 MAC"
fdb_has "$A" 5001 "$b1" && ok "VNI 5001 FDB has the remote tenant-1 MAC" ||
    bad "VNI 5001 FDB missing the remote tenant-1 MAC"
fdb_has "$A" 5002 "$b2" && ok "VNI 5002 FDB has the remote tenant-2 MAC" ||
    bad "VNI 5002 FDB missing the remote tenant-2 MAC"

out=$(tenant_ping "$A" tenant 2001:db8:50::20 5)
grep -q ' 0% packet loss' <<<"$out" && ok "tenant-1 A -> B forwarding" ||
    bad "tenant-1 A -> B forwarding"
out=$(tenant_ping "$A" tenant2 2001:db8:60::20 5)
grep -q ' 0% packet loss' <<<"$out" && ok "tenant-2 A -> B forwarding" ||
    bad "tenant-2 A -> B forwarding"
out=$(tenant_ping "$A" tenant 2001:db8:60::20 3)
if grep -q ' 0% packet loss' <<<"$out"; then
    bad "tenant-1 reached tenant-2 across VNIs"
else
    ok "tenant-1 cannot reach tenant-2 across VNIs"
fi

# Speed the withdrawal test with a symmetric 3s/9s BGP timer; this is a
# test-fixture runtime change, not product configuration.
vty_multi "$A" 'configure terminal' 'router bgp 65010' \
    'neighbor 2001:db8:10::2 timers 3 9' 'end' >/dev/null
vty_multi "$B" 'configure terminal' 'router bgp 65010' \
    'neighbor 2001:db8:10::1 timers 3 9' 'end' >/dev/null
docker stop "$B" >/dev/null 2>&1 || true
if wait_bgp_down "$A"; then
    ok "VTEP withdrawal detected after site B stop"
else
    bad "VTEP withdrawal was not detected"
fi
sleep 2
evpn_mac_no "$A" 5001 "$b1" && ok "VNI 5001 remote tenant-1 MAC withdrawn" ||
    bad "VNI 5001 remote tenant-1 MAC was not withdrawn"
evpn_mac_no "$A" 5002 "$b2" && ok "VNI 5002 remote tenant-2 MAC withdrawn" ||
    bad "VNI 5002 remote tenant-2 MAC was not withdrawn"
fdb_no "$A" 5001 "$b1" && ok "VNI 5001 remote FDB entry cleaned" ||
    bad "VNI 5001 remote FDB entry remained"
fdb_no "$A" 5002 "$b2" && ok "VNI 5002 remote FDB entry cleaned" ||
    bad "VNI 5002 remote FDB entry remained"
out=$(tenant_ping "$A" tenant 2001:db8:50::20 3)
grep -q ' 0% packet loss' <<<"$out" && bad "tenant-1 forwarding survived VTEP withdrawal" ||
    ok "tenant-1 forwarding fails after VTEP withdrawal"
out=$(tenant_ping "$A" tenant2 2001:db8:60::20 3)
grep -q ' 0% packet loss' <<<"$out" && bad "tenant-2 forwarding survived VTEP withdrawal" ||
    ok "tenant-2 forwarding fails after VTEP withdrawal"

vty_multi "$A" 'configure terminal' 'router bgp 65010' \
    'neighbor 2001:db8:10::2 timers 180 60' 'end' >/dev/null
# Recover with a fresh site-B container: restarting the same container leaves
# a stale /run/netns/evpn0 entry whose inode no longer matches the ownership
# record, and the product correctly refuses to adopt it.  A fresh container has
# the same VTEP/AS/RD/RT configuration and a clean runtime state.
docker rm -f "$B" >/dev/null 2>&1 || true
B="evpn-mvni-b2-$$"
if start_site "$B" B 10.0.0.2 2001:db8:10::2/64 2001:db8:10::1 \
    65010:21 65010:22 2001:db8:50::20/64 2001:db8:60::20/64 &&
    wait_apply "$B" && wait_bgp "$A" && wait_bgp "$B"; then
    ok "site B recovered with a fresh container and both EVPN sessions re-established"
else
    bad "site B recovery or EVPN session re-establishment failed"
    docker exec "$B" sh -c 'cat /tmp/lab/apply.log 2>/dev/null' >&2 || true
fi
for _ in $(seq 1 60); do
    evpn_mac_has "$A" 5001 "$(mac_of "$B" tenant tap)" &&
        evpn_mac_has "$A" 5002 "$(mac_of "$B" tenant2 tap2)" && break
    sleep 1
done
b1=$(mac_of "$B" tenant tap)
b2=$(mac_of "$B" tenant2 tap2)
evpn_mac_has "$A" 5001 "$b1" && ok "VNI 5001 remote MAC recovered" ||
    bad "VNI 5001 remote MAC did not recover"
evpn_mac_has "$A" 5002 "$b2" && ok "VNI 5002 remote MAC recovered" ||
    bad "VNI 5002 remote MAC did not recover"
for _ in $(seq 1 30); do
    fdb_has "$A" 5001 "$b1" && fdb_has "$A" 5002 "$b2" && break
    sleep 1
done
fdb_has "$A" 5001 "$b1" && ok "VNI 5001 remote FDB recovered" ||
    bad "VNI 5001 remote FDB did not recover"
fdb_has "$A" 5002 "$b2" && ok "VNI 5002 remote FDB recovered" ||
    bad "VNI 5002 remote FDB did not recover"
# Bounded forwarding convergence after the fresh VTEP.  The fresh container
# has new tenant MACs, so the local tenant's NDP cache still maps the old MAC.
# Dropping the stale entry is a client-side cache operation in the fixture, not
# a product action; the product must only need the new EVPN MAC/FDB state.
converge_tenant_forwarding() {
    local site=$1 ns=$2 dst=$3 deadline=$(( $(date +%s) + 60 )) out
    while [ "$(date +%s)" -lt "$deadline" ]; do
        out=$(tenant_ping "$site" "$ns" "$dst" 3)
        grep -q ' 0% packet loss' <<<"$out" && return 0
        docker exec "$site" sh -c "ip netns exec $ns ip -6 neigh del $dst dev $([ "$ns" = tenant ] && echo tap || echo tap2)" \
            >/dev/null 2>&1 || true
        sleep 2
    done
    return 1
}
converge_tenant_forwarding "$A" tenant 2001:db8:50::20 &&
    ok "tenant-1 forwarding recovered" || bad "tenant-1 forwarding did not recover"
converge_tenant_forwarding "$A" tenant2 2001:db8:60::20 &&
    ok "tenant-2 forwarding recovered" || bad "tenant-2 forwarding did not recover"

# Remove VNI 5002 from both desired states; VNI 5001 must survive.
for name in "$A" "$B"; do
    docker exec "$name" sh -c \
        "sed -i '/^protocols evpn evpn0 vni 5002/d; /^interfaces bridge br5002/d' /tmp/lab/db" \
        >/dev/null 2>&1 || true
done
if run_apply "$A" && run_apply "$B"; then
    ok "individual VNI-5002 removal applied on both sites"
else
    bad "individual VNI-5002 removal failed"
    for n in "$A" "$B"; do
        printf '--- %s apply log ---\n' "$n" >&2
        docker exec "$n" sh -c 'cat /tmp/lab/apply2.log 2>/dev/null' >&2 || true
        printf '--- %s supervisor log ---\n' "$n" >&2
        docker exec "$n" sh -c 'tail -20 /tmp/lab/hold.log 2>/dev/null' >&2 || true
        printf '--- %s ready/state ---\n' "$n" >&2
        docker exec "$n" sh -c 'cat /tmp/lab/state/evpn0/ready 2>/dev/null; echo ...; sed -n "1,8p" /tmp/lab/state/evpn0/state' >&2 || true
    done
fi
for _ in $(seq 1 60); do
    vni_present "$A" 5001 && vni_present "$B" 5001 &&
        vni_absent "$A" 5002 && vni_absent "$B" 5002 && break
    sleep 1
done
vni_present "$A" 5001 && ok "site A retained VNI 5001" || bad "site A lost VNI 5001"
vni_present "$B" 5001 && ok "site B retained VNI 5001" || bad "site B lost VNI 5001"
vni_absent "$A" 5002 && ok "site A removed VNI 5002" || bad "site A still reports VNI 5002"
vni_absent "$B" 5002 && ok "site B removed VNI 5002" || bad "site B still reports VNI 5002"
out=$(tenant_ping "$A" tenant 2001:db8:50::20 5)
grep -q ' 0% packet loss' <<<"$out" && ok "surviving VNI 5001 tenant-1 forwarding" ||
    bad "surviving VNI 5001 tenant-1 forwarding failed"
out=$(tenant_ping "$A" tenant2 2001:db8:60::20 3)
grep -q ' 0% packet loss' <<<"$out" && bad "removed VNI 5002 tenant-2 forwarding still works" ||
    ok "removed VNI 5002 tenant-2 forwarding fails"

# Reapplying the resulting configuration must be idempotent: no mutation of
# the surviving VNI, no generation churn, both sites still healthy.
gen_a_before=$(state_get "$A" generation)
inv_a_before=$(docker exec "$A" sh -c 'sha256sum /tmp/lab/state/evpn0/inventory')
if run_apply "$A" && run_apply "$B"; then
    gen_a_after=$(state_get "$A" generation)
    inv_a_after=$(docker exec "$A" sh -c 'sha256sum /tmp/lab/state/evpn0/inventory')
    if [ "$gen_a_before" = "$gen_a_after" ] && [ "$inv_a_before" = "$inv_a_after" ] &&
        vni_present "$A" 5001 && vni_absent "$A" 5002; then
        ok "reapplying the reduced configuration is idempotent (same generation and inventory)"
    else
        bad "idempotent reapply (generation $gen_a_before/$gen_a_after inventory changed=$([ "$inv_a_before" = "$inv_a_after" ] && echo no || echo yes))"
    fi
else
    bad "idempotent reapply failed"
    docker exec "$A" sh -c 'cat /tmp/lab/apply2.log 2>/dev/null' >&2 || true
fi

# Reintroducing VNI 5002 must succeed and restore the two-VNI topology.
add_vni2() {
    local name=$1 rd=$2
    docker exec "$name" sh -c "cat >> /tmp/lab/db <<EOF
protocols evpn evpn0 vni 5002|
protocols evpn evpn0 vni 5002 mtu|1430
protocols evpn evpn0 vni 5002 route-distinguisher|$rd
protocols evpn evpn0 vni 5002 route-target|
protocols evpn evpn0 vni 5002 route-target import|65010:5002
protocols evpn evpn0 vni 5002 route-target export|65010:5002
protocols evpn evpn0 vni 5002 tenant|
protocols evpn evpn0 vni 5002 tenant bridge|br5002
interfaces bridge br5002|
interfaces bridge br5002 mtu|1430
EOF"
}
add_vni2 "$A" 65010:12 || bad "cannot restore VNI 5002 on site A"
add_vni2 "$B" 65010:22 || bad "cannot restore VNI 5002 on site B"
if run_apply "$A" && run_apply "$B"; then
    for _ in $(seq 1 60); do
        vni_present "$A" 5002 && vni_present "$B" 5002 && break
        sleep 1
    done
    if vni_present "$A" 5002 && vni_present "$B" 5002; then
        ok "VNI 5002 reintroduced on both sites"
    else
        bad "VNI 5002 reintroduction did not report the VNI"
    fi
    converge_tenant_forwarding "$A" tenant2 2001:db8:60::20 &&
        ok "VNI 5002 reintroduced: tenant-2 forwarding restored" ||
        bad "VNI 5002 reintroduced but tenant-2 forwarding did not converge"
else
    bad "VNI 5002 reintroduction failed"
    docker exec "$A" sh -c 'cat /tmp/lab/apply2.log 2>/dev/null' >&2 || true
    docker exec "$B" sh -c 'cat /tmp/lab/apply2.log 2>/dev/null' >&2 || true
fi

if [ -n "$EVIDENCE_DIR" ]; then
    {
        printf 'topology=two-site-two-vni-native-reference\n'
        printf 'runtime_sha256=%s\n' "$actual_sha"
        printf 'site_a_vtep=2001:db8:10::1 site_b_vtep=2001:db8:10::2\n'
        printf 'vni=5001/5002 rt=65010:5001/65010:5002\n'
        printf 'tenant_1=2001:db8:50::10/::20 tenant_2=2001:db8:60::10/::20\n'
    } >"$EVIDENCE_DIR/topology.txt"
    for n in "$A" "$B"; do
        vty "$n" 'show evpn vni' >"$EVIDENCE_DIR/$n-vni.txt" 2>/dev/null || true
        vty "$n" 'show evpn mac vni 5001' >"$EVIDENCE_DIR/$n-mac-vni5001.txt" 2>/dev/null || true
        vty "$n" 'show evpn mac vni 5002' >"$EVIDENCE_DIR/$n-mac-vni5002.txt" 2>/dev/null || true
        docker exec "$n" sh -c 'ip netns exec evpn0 bridge fdb show dev vxlan5001' \
            >"$EVIDENCE_DIR/$n-fdb-vni5001.txt" 2>/dev/null || true
        docker exec "$n" sh -c 'ip netns exec evpn0 bridge fdb show dev vxlan5002' \
            >"$EVIDENCE_DIR/$n-fdb-vni5002.txt" 2>/dev/null || true
    done
    (
        cd "$EVIDENCE_DIR" || exit 1
        sha256sum -- * >SHA256SUMS 2>/dev/null || true
    )
fi

printf 'multi-VNI integration: pass=%s fail=%s blocked=%s\n' "$PASS" "$FAIL" "$BLOCKED"
[ "$FAIL" -eq 0 ]
