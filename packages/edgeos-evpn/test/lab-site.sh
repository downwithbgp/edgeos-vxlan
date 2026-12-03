#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
#
# lab-site.sh -- isolated native-reference EVPN site used by
# integration-netns.sh.  This is a test adapter: the native FRR build is
# placed at the consumer-contract paths, a fake dpkg-query and systemctl
# stand in for the target package manager/service manager, and the EdgeOS
# config API is a fixture.  It is never installed by edgeos-evpn.

set -u
REPO=${EVPN_REPO:-/workspace}
LAB=${EVPN_LAB_DIR:-/tmp/lab}
LAB_APPLY=${LAB_APPLY:-1}
# shellcheck disable=SC1091
. "$REPO/packages/edgeos-evpn/test/gate-fixture.sh"
R=/usr/lib/edgeos-frr/10.7.1
SITE_VTEP=${SITE_VTEP:?}
SITE_PEER=${SITE_PEER:?}
SITE_RD=${SITE_RD:?}
SITE_ROUTER_ID=${SITE_ROUTER_ID:?}
SITE_TENANT_ADDR=${SITE_TENANT_ADDR:?}
SITE_NAME=${SITE_NAME:-site}
SITE_VNI=${SITE_VNI:-5001}
SITE_RT=${SITE_RT:-65010:5001}
SITE_VNI2=${SITE_VNI2:-}
SITE_RD2=${SITE_RD2:-}
SITE_RT2=${SITE_RT2:-}
SITE_TENANT2_ADDR=${SITE_TENANT2_ADDR:-}
if [ -n "$SITE_VNI2" ]; then
    if [ -z "$SITE_RD2" ] || [ -z "$SITE_RT2" ] || [ -z "$SITE_TENANT2_ADDR" ]; then
        echo "missing SITE_RD2/SITE_RT2/SITE_TENANT2_ADDR for SITE_VNI2" >&2
        exit 2
    fi
fi

mkdir -p "$LAB" "$R"/bin "$R"/lib "$R"/share/yang "$R"/etc/frr
rm -f "$LAB/instance.pid" "$LAB/guard.pid" 2>/dev/null || true
mkdir -p /opt/frr-ref/etc/frr /opt/frr-ref/var/run /opt/frr-ref/var/lib
: >/opt/frr-ref/etc/frr/mgmtd.conf
mkdir -p /run/edgeos-frr/frr/evpn0 /run/edgeos-frr/lib/frr/evpn0
rm -f /opt/frr-ref/var/run/frr /opt/frr-ref/var/lib/frr
ln -sfn /run/edgeos-frr/frr /opt/frr-ref/var/run/frr
ln -sfn /run/edgeos-frr/lib/frr /opt/frr-ref/var/lib/frr

# Underlay transport: a VLAN on the container veth.  The Docker IPv6 bridge
# forwards tagged frames; the VTEP address lives on the macvlan in evpn0.
ip link add link eth0 name eth0.10 type vlan id 10 2>/dev/null || true
ip link set eth0.10 up
ip link set eth0 up

# EdgeOS tenant bridges and tenant host namespaces.
BR1=br$SITE_VNI
ip link add name "$BR1" type bridge 2>/dev/null || true
ip link set "$BR1" mtu 1430
ip link set "$BR1" up
ip netns add tenant 2>/dev/null || true
ip netns exec tenant ip link set lo up
ip link add ta mtu 1430 type veth peer name tap mtu 1430 2>/dev/null || true
ip link set tap netns tenant 2>/dev/null || true
ip link set ta master "$BR1"
ip link set ta up
ip netns exec tenant ip link set tap up
ip netns exec tenant ip addr add "$SITE_TENANT_ADDR" dev tap 2>/dev/null || true

if [ -n "$SITE_VNI2" ]; then
    BR2=br$SITE_VNI2
    ip link add name "$BR2" type bridge 2>/dev/null || true
    ip link set "$BR2" mtu 1430
    ip link set "$BR2" up
    ip netns add tenant2 2>/dev/null || true
    ip netns exec tenant2 ip link set lo up
    ip link add ta2 mtu 1430 type veth peer name tap2 mtu 1430 2>/dev/null || true
    ip link set tap2 netns tenant2 2>/dev/null || true
    ip link set ta2 master "$BR2"
    ip link set ta2 up
    ip netns exec tenant2 ip link set tap2 up
    ip netns exec tenant2 ip addr add "$SITE_TENANT2_ADDR" dev tap2 2>/dev/null || true
fi

# Native reference runtime at the consumer-contract paths.
for d in mgmtd zebra bgpd; do ln -sf /opt/frr-ref/sbin/$d "$R/bin/$d"; done
ln -sf /opt/frr-ref/bin/vtysh "$R/bin/vtysh"
cp /runtime-hold "$R/bin/edgeos-frr-runtime-hold"
chmod 0755 "$R/bin/edgeos-frr-runtime-hold"
{
    echo "dir - bin"
    echo "symlink - bin/mgmtd -> /opt/frr-ref/sbin/mgmtd"
    echo "symlink - bin/zebra -> /opt/frr-ref/sbin/zebra"
    echo "symlink - bin/bgpd -> /opt/frr-ref/sbin/bgpd"
    echo "symlink - bin/vtysh -> /opt/frr-ref/bin/vtysh"
    printf '%s 755 bin/edgeos-frr-runtime-hold\n' "$(sha256sum "$R/bin/edgeos-frr-runtime-hold" | cut -d' ' -f1)"
    echo "dir - lib"
    echo "dir - share"
    echo "dir - share/yang"
    echo "dir - etc"
    echo "dir - etc/frr"
} >"$R/share/payload.manifest"
payload_sha=$(sha256sum "$R/share/payload.manifest" | cut -d' ' -f1)
cat >"$R/share/edgeos-frr-runtime.manifest" <<EOF
runtime-format=1
package-version=10.7.1+edgeos3.0.1.e50-1
target-profile=er-x-edgeos3.0.1-4.14.54-UBNT-mipsel
build-identity=sha256:native-reference-$SITE_NAME
payload-manifest=share/payload.manifest
payload-manifest-sha256=$payload_sha
frr-version=10.7.1
architecture=mipsel
isa=mips32r2
abi=o32
float-abi=fpxx
interpreter=/lib/ld.so.1
glibc-max-required=2.39
bin-dir=/usr/lib/edgeos-frr/10.7.1/bin
lib-dir=/usr/lib/edgeos-frr/10.7.1/lib
yang-dir=/usr/lib/edgeos-frr/10.7.1/share/yang
config-dir=/usr/lib/edgeos-frr/10.7.1/etc/frr
run-dir=/run/edgeos-frr
pathspace-run-dir=/run/edgeos-frr/frr
pathspace-libstate-dir=/run/edgeos-frr/lib/frr
daemons=mgmtd,zebra,bgpd
management-executables=vtysh,mgmtd
daemon-executables=mgmtd,zebra,bgpd
client-executables=vtysh
lifecycle-helper=/usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold
runtime-prefix=/usr/lib/edgeos-frr/10.7.1
current-prefix=/usr/lib/edgeos-frr/current
supported-mode=coherent-mgmtd
no-mgmtd-fallback=forbidden
run-as=root
capabilities=none
service-units=none
auto-start=none
EOF
ln -sfn 10.7.1 /usr/lib/edgeos-frr/current

cat >/usr/local/bin/dpkg-query <<'EOF'
#!/bin/sh
for a in "$@"; do
    case "$a" in
        *edgeos-frr-runtime*) echo "install ok installed"; exit 0 ;;
        *edgeos-evpn*) echo "0.5.3+edgeos3.0.1.e50"; exit 0 ;;
    esac
done
exit 1
EOF
chmod 0755 /usr/local/bin/dpkg-query

cat >"$LAB/systemctl" <<'EOF'
#!/bin/bash
LAB=/tmp/lab
R=/usr/lib/edgeos-frr/current
case "$1" in
    start)
        shift
        [ "${1:-}" = --no-block ] && shift
        unit=${1:-}
        case "$unit" in
            edgeos-evpn@*.service)
                inst=${unit#edgeos-evpn@}; inst=${inst%.service}
                if [ -f "$LAB/instance.pid" ] && kill -0 "$(cat "$LAB/instance.pid")" 2>/dev/null; then
                    exit 0
                fi
                setsid "$R/bin/edgeos-frr-runtime-hold" \
                    --instance "$inst" --runtime-prefix "$R" \
                    --expect-version 10.7.1+edgeos3.0.1.e50-1 \
                    --expect-profile er-x-edgeos3.0.1-4.14.54-UBNT-mipsel \
                    -- /workspace/packages/edgeos-evpn/src/evpn-instance-run \
                    >"$LAB/hold.log" 2>&1 </dev/null 9>&- 8>&- &
                echo $! >"$LAB/instance.pid"
                exit 0
                ;;
            edgeos-evpn-guard@*.service)
                inst=${unit#edgeos-evpn-guard@}; inst=${inst%.service}
                setsid /workspace/packages/edgeos-evpn/src/evpn-guard "$inst" \
                    >"$LAB/guard.log" 2>&1 </dev/null 9>&- 8>&- &
                echo $! >"$LAB/guard.pid"
                exit 0
                ;;
        esac
        exit 0
        ;;
    is-active)
        shift
        [ "${1:-}" = --quiet ] && shift
        unit=${1:-}
        case "$unit" in
            edgeos-evpn@*.service)
                if [ -f "$LAB/instance.pid" ] && kill -0 "$(cat "$LAB/instance.pid")" 2>/dev/null; then
                    exit 0
                fi
                exit 3
                ;;
            edgeos-evpn-guard@*.service)
                if [ -f "$LAB/guard.pid" ] && kill -0 "$(cat "$LAB/guard.pid")" 2>/dev/null; then
                    exit 0
                fi
                exit 3
                ;;
        esac
        exit 3
        ;;
    stop)
        shift
        unit=${1:-}
        case "$unit" in
            edgeos-evpn@*.service)
                if [ -f "$LAB/instance.pid" ]; then
                    pid=$(cat "$LAB/instance.pid")
                    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
                    for _ in $(seq 1 30); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
                    rm -f "$LAB/instance.pid"
                fi
                ;;
            edgeos-evpn-guard@*.service)
                if [ -f "$LAB/guard.pid" ]; then
                    kill -TERM "$(cat "$LAB/guard.pid")" 2>/dev/null || true
                    rm -f "$LAB/guard.pid"
                fi
                ;;
        esac
        exit 0
        ;;
esac
exit 0
EOF
chmod 0755 "$LAB/systemctl"

cat >"$LAB/api" <<'EOF'
#!/bin/bash
DB=/tmp/lab/db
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
chmod 0755 "$LAB/api"

cat >"$LAB/db" <<EOF
protocols evpn evpn0|
protocols evpn evpn0 vtep|
protocols evpn evpn0 vtep underlay-interface|eth0.10
protocols evpn evpn0 vtep local-address|$SITE_VTEP
protocols evpn evpn0 bgp|
protocols evpn evpn0 bgp local-as|65010
protocols evpn evpn0 bgp router-id|$SITE_ROUTER_ID
protocols evpn evpn0 bgp neighbor|
protocols evpn evpn0 bgp neighbor $SITE_PEER|
protocols evpn evpn0 bgp neighbor $SITE_PEER remote-as|65010
protocols evpn evpn0 vni|
protocols evpn evpn0 vni $SITE_VNI|
protocols evpn evpn0 vni $SITE_VNI mtu|1430
protocols evpn evpn0 vni $SITE_VNI route-distinguisher|$SITE_RD
protocols evpn evpn0 vni $SITE_VNI route-target|
protocols evpn evpn0 vni $SITE_VNI route-target import|$SITE_RT
protocols evpn evpn0 vni $SITE_VNI route-target export|$SITE_RT
protocols evpn evpn0 vni $SITE_VNI tenant|
protocols evpn evpn0 vni $SITE_VNI tenant bridge|$BR1
interfaces bridge $BR1|
interfaces bridge $BR1 mtu|1430
EOF
if [ -n "$SITE_VNI2" ]; then
    cat >>"$LAB/db" <<EOF
protocols evpn evpn0 vni $SITE_VNI2|
protocols evpn evpn0 vni $SITE_VNI2 mtu|1430
protocols evpn evpn0 vni $SITE_VNI2 route-distinguisher|$SITE_RD2
protocols evpn evpn0 vni $SITE_VNI2 route-target|
protocols evpn evpn0 vni $SITE_VNI2 route-target import|$SITE_RT2
protocols evpn evpn0 vni $SITE_VNI2 route-target export|$SITE_RT2
protocols evpn evpn0 vni $SITE_VNI2 tenant|
protocols evpn evpn0 vni $SITE_VNI2 tenant bridge|$BR2
interfaces bridge $BR2|
interfaces bridge $BR2 mtu|1430
EOF
fi

write_test_gate "$LAB/gate"

# Deterministic fault adapter.  It wraps only `ip`; the production reconciler
# code path is unchanged.  EVPN_FAULT and EVPN_FAULT_CLEANUP are substrings;
# EVPN_FAULT_KILL_WATCHDOG is a substring that kills the recorded watchdog
# before the command, and EVPN_FAULT_SLEEP_PATTERN + EVPN_FAULT_SLEEP pause a
# command for interruption tests.
REAL_IP=$(command -v ip)
cat >"$LAB/ip-fault" <<EOF
#!/bin/sh
fault=0
if [ -n "\${EVPN_FAULT:-}" ]; then
    case "\$*" in *"\$EVPN_FAULT"*) fault=1 ;; esac
fi
if [ -n "\${EVPN_FAULT_CLEANUP:-}" ]; then
    case "\$*" in *"\$EVPN_FAULT_CLEANUP"*) fault=1 ;; esac
fi
if [ "\$fault" = 1 ]; then
    echo "injected fault: \$*" >&2
    exit 1
fi
if [ -n "\${EVPN_FAULT_KILL_WATCHDOG:-}" ]; then
    case "\$*" in *"\$EVPN_FAULT_KILL_WATCHDOG"*)
        wpid=\$(awk -F= '/^watchdog_pid=/{print \$2}' "$LAB/state/evpn0/auth" 2>/dev/null)
        if [ -n "\$wpid" ]; then kill -9 "\$wpid" 2>/dev/null || true; fi
        ;;
    esac
fi
if [ -n "\${EVPN_FAULT_SLEEP_PATTERN:-}" ]; then
    case "\$*" in *"\$EVPN_FAULT_SLEEP_PATTERN"*)
        : > "$LAB/fault.active"
        sleep "\${EVPN_FAULT_SLEEP:-1}"
        ;;
    esac
fi
exec "$REAL_IP" "\$@"
EOF
chmod 0755 "$LAB/ip-fault"
export EVPN_IP="$LAB/ip-fault"

export EVPN_TEST_MODE=1
export EVPN_CLI_API="$LAB/api"
export EVPN_SYSTEMCTL="$LAB/systemctl"
export EVPN_STATE_ROOT="$LAB/state"
export EVPN_RUNTIME_CURRENT=/usr/lib/edgeos-frr/current
export EVPN_PACKAGE_VERSION_OVERRIDE=0.5.3+edgeos3.0.1.e50
export EVPN_MTU_LIMIT=8024
export EVPN_ADDR="$REPO/packages/edgeos-evpn/src/evpn-addr"
export EVPN_LIBEXEC_DIR="$REPO/packages/edgeos-evpn/src"
export EVPN_BRIDGE_GATE_FILE="$LAB/gate"

# Reusable apply wrapper so a later `docker exec` sees the same fixture
# environment as the initial lab apply.  The production `apply` path is used.
cat >"$LAB/apply" <<EOF
#!/bin/sh
export EVPN_TEST_MODE=1
export EVPN_CLI_API='$EVPN_CLI_API'
export EVPN_SYSTEMCTL='$EVPN_SYSTEMCTL'
export EVPN_STATE_ROOT='$EVPN_STATE_ROOT'
export EVPN_RUNTIME_CURRENT='$EVPN_RUNTIME_CURRENT'
export EVPN_PACKAGE_VERSION_OVERRIDE='$EVPN_PACKAGE_VERSION_OVERRIDE'
export EVPN_MTU_LIMIT='$EVPN_MTU_LIMIT'
export EVPN_ADDR='$EVPN_ADDR'
export EVPN_LIBEXEC_DIR='$EVPN_LIBEXEC_DIR'
export EVPN_BRIDGE_GATE_FILE='$EVPN_BRIDGE_GATE_FILE'
export EVPN_TEST_FIRMWARE_IDENTITY='$EVPN_TEST_FIRMWARE_IDENTITY'
export EVPN_TEST_KERNEL_IDENTITY='$EVPN_TEST_KERNEL_IDENTITY'
export EVPN_TEST_KERNEL_BUILD='$EVPN_TEST_KERNEL_BUILD'
export EVPN_TEST_BRIDGE_ENGINE_IDENTITY='$EVPN_TEST_BRIDGE_ENGINE_IDENTITY'
export EVPN_TEST_CONFIG_ENGINE_VERSION='$EVPN_TEST_CONFIG_ENGINE_VERSION'
export EVPN_TEST_FILE_UID=0
export EVPN_IP='$EVPN_IP'
exec "$REPO/packages/edgeos-evpn/src/evpn-reconcile" apply evpn0
EOF
chmod 0755 "$LAB/apply"

rm -f "$LAB/apply.rc" "$LAB/ready" 2>/dev/null || true
if [ "$LAB_APPLY" = 1 ]; then
    "$LAB/apply" >"$LAB/apply.log" 2>&1
    rc=$?
    echo "$rc" >"$LAB/apply.rc"
    echo "=== $SITE_NAME apply rc=$rc ==="
    cat "$LAB/apply.log"
else
    echo ready >"$LAB/ready"
fi
sleep infinity
