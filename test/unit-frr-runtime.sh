#!/bin/bash
# shellcheck disable=SC2015,SC1091,SC2016,SC2086,SC2181
# Off-device contract tests for the edgeos-frr-runtime product tooling.
#
# No root, no network, no target rootfs and no package build are required.
# The tests exercise the build-input manifest, the runtime manifest parser,
# the consumer lifecycle helper and the maintainer-script guard.
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD="$ROOT/build/frr-runtime"
HELPER="$BUILD/tools/edgeos-frr-runtime-hold.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() {
    FAIL=$((FAIL + 1))
    printf 'FAIL: %s\n' "$1"
    [ -s "$TMP/err" ] && sed 's/^/    err: /' "$TMP/err" | tail -8
}

# --------------------------------------------------------------- build inputs
if bash -c '. "$1/lib.sh"; frr_inputs_validate "$1/inputs.conf"' _ "$BUILD" >/dev/null 2>&1; then
    ok
else
    bad "inputs.conf validates"
fi

printf 'good=value\n' >"$TMP/good.conf"
printf 'bad line without equals\n' >"$TMP/bad-line.conf"
printf 'good=value with space\n' >"$TMP/bad-value.conf"
printf 'good=$(touch /tmp/pwned)\n' >"$TMP/bad-subst.conf"
for f in good bad-line bad-value bad-subst; do
    if bash -c '. "$1/lib.sh"; frr_inputs_validate "$2"' _ "$BUILD" "$TMP/$f.conf" >/dev/null 2>&1; then
        rc=0
    else
        rc=1
    fi
    case "$f:$rc" in
        good:0|bad-line:1|bad-value:1|bad-subst:1) ok ;;
        *) bad "input validation $f (rc=$rc)" ;;
    esac
done

if bash -c '. "$1/lib.sh"; frr_input_get no-such-key "$1/inputs.conf"' _ "$BUILD" >/dev/null 2>&1; then
    bad "missing input key is rejected"
else
    ok
fi

INPUT_IMAGE=$(bash -c '. "$1/lib.sh"; frr_input_get toolchain-image "$1/inputs.conf"' _ "$BUILD")
DOCKERFILE_FROM=$(sed -n 's/^FROM //p' "$BUILD/Dockerfile" | head -1)
[ "$INPUT_IMAGE" = "$DOCKERFILE_FROM" ] && ok || bad "Dockerfile FROM matches inputs"
case "$DOCKERFILE_FROM" in
    *@sha256:*) ok ;;
    *) bad "Dockerfile image is digest-pinned" ;;
esac

# Every archive named in inputs.conf has a digest in sources.sha256.
for pair in "frr-archive frr-archive-sha256" "pcre2-archive pcre2-sha256" \
            "json-c-archive json-c-sha256" "libyang-archive libyang-sha256" \
            "ncurses-archive ncurses-sha256" "readline-archive readline-sha256" \
            "host-python-archive host-python-sha256" "host-cmake-archive host-cmake-sha256"; do
    set -- $pair
    name=$(bash -c '. "$1/lib.sh"; frr_input_get "$2" "$1/inputs.conf"' _ "$BUILD" "$1")
    sha=$(bash -c '. "$1/lib.sh"; frr_input_get "$2" "$1/inputs.conf"' _ "$BUILD" "$2")
    if grep -qxF "$sha  $name" "$BUILD/sources.sha256"; then
        ok
    else
        bad "sources.sha256 pins $name"
    fi
done

# The product patches are the retained research patches, byte for byte.
for p in 0001 0002; do
    name=$(bash -c '. "$1/lib.sh"; frr_input_get "patch-$2" "$1/inputs.conf"' _ "$BUILD" "$p")
    expected=$(bash -c '. "$1/lib.sh"; frr_input_get "patch-$2-sha256" "$1/inputs.conf"' _ "$BUILD" "$p")
    actual=$(sha256sum "$BUILD/$name" | awk '{print $1}')
    [ "$actual" = "$expected" ] && ok || bad "patch $p digest matches inputs"
done
sha256sum "$BUILD/patches/0001-lib-mgmt_msg-avoid-unaligned-send-side-header-store.patch" \
         "$BUILD/patches/0002-tests-lib-add-mgmt_msg-send-path-serialization-test.patch" |
    awk '{print $1}' >"$TMP/product-patches.sha"
sha256sum "$ROOT/test/research/frr-mips-align/patches/0001-lib-mgmt_msg-avoid-unaligned-send-side-header-store.patch" \
         "$ROOT/test/research/frr-mips-align/patches/0002-tests-lib-add-mgmt_msg-send-path-serialization-test.patch" |
    awk '{print $1}' >"$TMP/research-patches.sha"
cmp -s "$TMP/product-patches.sha" "$TMP/research-patches.sha" &&
    ok || bad "product patches match retained research identities"

# Version, epoch and changelog agree.
INPUT_VERSION=$(bash -c '. "$1/lib.sh"; frr_input_get package-version "$1/inputs.conf"' _ "$BUILD")
CHANGELOG_VERSION=$(dpkg-parsechangelog -l "$BUILD/debian/changelog" -S Version)
[ "$INPUT_VERSION" = "$CHANGELOG_VERSION" ] && ok || bad "input version matches changelog"
INPUT_EPOCH=$(bash -c '. "$1/lib.sh"; frr_input_get source-date-epoch "$1/inputs.conf"' _ "$BUILD")
CHANGELOG_EPOCH=$(dpkg-parsechangelog -l "$BUILD/debian/changelog" -S Timestamp)
[ "$INPUT_EPOCH" = "$CHANGELOG_EPOCH" ] && ok || bad "input epoch matches changelog"
case "$INPUT_VERSION" in
    *+edgeos3.0.1.e50-*) ok ;;
    *) bad "package version carries the target suffix and revision" ;;
esac
PREFIX=$(bash -c '. "$1/lib.sh"; frr_input_get runtime-prefix "$1/inputs.conf"' _ "$BUILD")
case "$PREFIX" in
    /usr/lib/edgeos-frr/*) ok ;;
    *) bad "runtime prefix is private and versioned" ;;
esac

# No vendored source tree or research-session path in the product build.
if git -C "$ROOT" ls-files -- 'build/frr-runtime/*.tar' 'build/frr-runtime/*.tar.gz' \
        'build/frr-runtime/*.tgz' | grep -q .; then
    bad "no vendored source archives"
else
    ok
fi
if grep -R -q -E '/home/vadim|/lab/|/mips-build' \
        "$BUILD" "$ROOT/scripts/build-frr-runtime.sh" 2>/dev/null; then
    bad "build tooling has no hidden research-session paths"
else
    ok
fi
grep -q -- '--network none' "$ROOT/scripts/build-frr-runtime.sh" &&
    ok || bad "container build disables the network"

# ------------------------------------------------------------ runtime manifest
ROOTFS="$TMP/root"
mkdir -p "$ROOTFS$PREFIX/bin" "$ROOTFS$PREFIX/lib" "$ROOTFS$PREFIX/share/yang" \
    "$ROOTFS$PREFIX/etc/frr" "$ROOTFS/usr/lib/edgeos-frr"
for exe in mgmtd zebra bgpd staticd vtysh; do
    printf '#!/bin/sh\nexit 0\n' >"$ROOTFS$PREFIX/bin/$exe"
    chmod 0755 "$ROOTFS$PREFIX/bin/$exe"
done
ln -s "${PREFIX##*/}" "$ROOTFS/usr/lib/edgeos-frr/current"
PAYLOAD_MANIFEST="$ROOTFS$PREFIX/share/payload.manifest"
{
    printf 'dir - bin\n'
    for exe in mgmtd zebra bgpd staticd vtysh; do
        printf '%s 755 bin/%s\n' \
            "$(sha256sum "$ROOTFS$PREFIX/bin/$exe" | awk '{print $1}')" "$exe"
    done
} >"$PAYLOAD_MANIFEST"
PAYLOAD_SHA=$(sha256sum "$PAYLOAD_MANIFEST" | awk '{print $1}')
cat >"$TMP/manifest" <<EOF
runtime-format=1
package-version=$INPUT_VERSION
target-profile=er-x-edgeos3.0.1-4.14.54-UBNT-mipsel
runtime-prefix=$PREFIX
architecture=mipsel
isa=mips32r2
abi=o32
float-abi=fpxx
interpreter=/lib/ld.so.1
glibc-max-required=2.19
bin-dir=$PREFIX/bin
lib-dir=$PREFIX/lib
yang-dir=$PREFIX/share/yang
config-dir=$PREFIX/etc/frr
daemons=mgmtd,zebra,bgpd,staticd
management-executables=vtysh,mgmtd
lifecycle-helper=$PREFIX/bin/edgeos-frr-runtime-hold
run-dir=/run/edgeos-frr
pathspace-run-dir=/run/edgeos-frr/frr
pathspace-libstate-dir=/run/edgeos-frr/lib/frr
payload-manifest=share/payload.manifest
payload-manifest-sha256=$PAYLOAD_SHA
supported-mode=coherent-mgmtd
no-mgmtd-fallback=forbidden
qualified-capabilities=mgmtd-frontend,alignment-regression
unqualified-capabilities=zebra-evpn-fdb-package-level
EOF
install -m 0644 "$TMP/manifest" "$ROOTFS$PREFIX/share/edgeos-frr-runtime.manifest"

# The helper parses the manifest as data and never evaluates it.
if grep -Eq '(^|[^[:alnum:]_])(eval|source)[[:space:]]' "$HELPER"; then
    bad "helper does not eval/source the manifest"
else
    ok
fi

# --------------------------------------------------------------- helper runs
RUNDIR="$ROOTFS/run/edgeos-frr"
marker="$RUNDIR/.lifecycle.package"
lock="$RUNDIR/.lifecycle.lock"
run_helper()
{
    EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" "$@"
}

# Basic activation, environment, instance directories and cleanup.
ENVOUT="$TMP/env.out"
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance inst0 --runtime-prefix "$PREFIX" \
        --expect-version "$INPUT_VERSION" --expect-profile er-x-edgeos3.0.1-4.14.54-UBNT-mipsel \
        -- /bin/sh -c 'printf "%s|%s|%s|%s\n" "$EDGEOS_FRR_INSTANCE" "$EDGEOS_FRR_RUN_DIR" "$EDGEOS_FRR_BIN_DIR" "$EDGEOS_FRR_PACKAGE_VERSION" >"$1"' sh "$ENVOUT" >/dev/null 2>"$TMP/err"; then
    ok
else
    bad "helper basic activation"
fi
[ "$(cat "$ENVOUT" 2>/dev/null)" = "inst0|/run/edgeos-frr/frr/inst0|$PREFIX/bin|$INPUT_VERSION" ] &&
    ok || bad "helper exported consumer environment"
[ -d "$RUNDIR/frr/inst0" ] && ok || bad "helper created instance run directory"
[ -d "$RUNDIR/lib/frr/inst0" ] && ok || bad "helper created instance libstate directory"
[ ! -e "$RUNDIR/.lifecycle.consumers/inst0.active" ] &&
    ok || bad "helper removed activation record"
[ "$(stat -c %a "$RUNDIR")" = 700 ] && ok || bad "runtime directory is 0700"
[ "$(stat -c %a "$RUNDIR/.lifecycle.lock")" = 600 ] && ok || bad "global lock is 0600"

# Payload digest mismatch is rejected.
cp "$ROOTFS$PREFIX/bin/zebra" "$TMP/zebra.payload"
printf '#!/bin/sh\nexit 1\n' >"$ROOTFS$PREFIX/bin/zebra"
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance corrupt --runtime-prefix "$PREFIX" \
        -- /bin/true >/dev/null 2>"$TMP/err"; then
    bad "corrupt payload is rejected"
else
    ok
fi
mv "$TMP/zebra.payload" "$ROOTFS$PREFIX/bin/zebra"

# A live child keeps the global lock after the supervisor is killed.
EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance orphan --runtime-prefix "$PREFIX" \
    -- /bin/sleep 30 >/dev/null 2>"$TMP/err" &
orphan_supervisor=$!
for _ in $(seq 1 100); do
    [ -e "$RUNDIR/.lifecycle.consumers/orphan.active/record" ] &&
        awk -F= '$1 == "child-pid" { found = 1 } END { exit !found }' \
            "$RUNDIR/.lifecycle.consumers/orphan.active/record" && break
    sleep 0.05
done
orphan_child=$(awk -F= '$1 == "child-pid" { print $2 }' "$RUNDIR/.lifecycle.consumers/orphan.active/record" 2>/dev/null || true)
kill -KILL "$orphan_supervisor" 2>/dev/null || true
wait "$orphan_supervisor" 2>/dev/null || true
sleep 0.2
if flock -n -x "$lock" true 2>/dev/null; then
    bad "killed supervisor released the lock while its child remained"
else
    ok
fi
[ -n "$orphan_child" ] && kill -KILL "$orphan_child" 2>/dev/null || true
for _ in $(seq 1 100); do
    flock -n -x "$lock" true 2>/dev/null && break
    [ -n "$orphan_child" ] && { kill -KILL "$orphan_child" 2>/dev/null || true; }
    sleep 0.05
done
rm -f "$marker"

# ---------------------------------------------------------- maintainer guard
assemble() # assemble NAME
{
    {
        printf '#!/bin/sh\n'
        cat "$BUILD/debian/lifecycle-functions.sh"
        printf '\n'
        cat "$BUILD/debian/$1.body"
    } >"$TMP/$1"
    chmod 0755 "$TMP/$1"
}
assemble preinst
assemble prerm
assemble postinst
assemble postrm

FAKEBIN="$TMP/fakebin"
mkdir -p "$FAKEBIN"
cat >"$FAKEBIN/cat" <<'EOF'
#!/bin/sh
case "$*" in
    "/etc/version") printf '%s\n' "${FAKE_EDGEOS_VERSION:-EdgeRouter.ER-e50.v3.0.1.5862409.test}" ;;
    *) exec /bin/cat "$@" ;;
esac
EOF
chmod 0755 "$FAKEBIN/cat"

run_init() # run_init NAME ARGS...
{
    local name=$1
    shift
    PATH="$FAKEBIN:$PATH" EDGEOS_FRR_ROOT="$ROOTFS" EDGEOS_FRR_RUN_DIR="$RUNDIR" \
        "$TMP/$name" "$@" >/dev/null 2>"$TMP/err"
}
marker="$RUNDIR/.lifecycle.package"
lock="$RUNDIR/.lifecycle.lock"

# A recycled PID with a different process identity is not the marker owner.
sleep 30 &
live_pid=$!
printf 'package=edgeos-frr-runtime\noperation=install\npid=%s\nboot-id=deadbeef\nstarttime=1\n' "$live_pid" >"$marker"
run_init preinst upgrade
[ $? -eq 0 ] && ok || bad "PID reuse with a different identity is treated as stale"
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true

# A live consumer record blocks package operations even without the global lock.
boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)
start=$(awk '{rest=$0; sub(/^.*\) /, "", rest); split(rest, a, " "); print a[20]}' "/proc/$$/stat" 2>/dev/null || true)
mkdir -p "$RUNDIR/.lifecycle.consumers/record.active"
printf 'instance=record\npid=%s\npid-boot-id=%s\npid-starttime=%s\n' "$$" "$boot" "$start" \
    >"$RUNDIR/.lifecycle.consumers/record.active/record"
run_init preinst upgrade
[ $? -ne 0 ] && ok || bad "live consumer record blocks a package operation"
rm -rf "$RUNDIR/.lifecycle.consumers/record.active"

# Wrong version/profile and missing executable fail closed.
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance badver --runtime-prefix "$PREFIX" \
        --expect-version 0.0.0 -- /bin/true >/dev/null 2>"$TMP/err"; then
    bad "wrong package version is rejected"
else
    ok
fi
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance badprof --runtime-prefix "$PREFIX" \
        --expect-profile wrong -- /bin/true >/dev/null 2>"$TMP/err"; then
    bad "wrong profile is rejected"
else
    ok
fi
mv "$ROOTFS$PREFIX/bin/zebra" "$TMP/zebra.saved"
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance missing --runtime-prefix "$PREFIX" \
        -- /bin/true >/dev/null 2>"$TMP/err"; then
    bad "missing daemon is rejected"
else
    ok
fi
mv "$TMP/zebra.saved" "$ROOTFS$PREFIX/bin/zebra"

# A hostile manifest value is rejected without execution.
cp "$ROOTFS$PREFIX/share/edgeos-frr-runtime.manifest" "$TMP/manifest.good"
sed 's/^package-version=.*/package-version=$(touch \/tmp\/frr-pwned)/' \
    "$TMP/manifest.good" >"$ROOTFS$PREFIX/share/edgeos-frr-runtime.manifest"
rm -f "$TMP/pwned"
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance hostile --runtime-prefix "$PREFIX" \
        -- /bin/true >/dev/null 2>"$TMP/err"; then
    bad "hostile manifest value is rejected"
else
    ok
fi
[ ! -e /tmp/frr-pwned ] && ok || bad "hostile manifest value did not execute"
install -m 0644 "$TMP/manifest.good" "$ROOTFS$PREFIX/share/edgeos-frr-runtime.manifest"


rm -f "$marker"
FAKE_EDGEOS_VERSION=Other run_init preinst install
[ $? -ne 0 ] && ok || bad "preinst rejects unsupported firmware"
[ ! -e "$marker" ] && ok || bad "rejected firmware created no marker"

run_init preinst install
[ $? -eq 0 ] && ok || bad "preinst accepts supported firmware"
[ -e "$marker" ] && ok || bad "preinst created the package marker"
[ -e "$lock" ] && ok || bad "preinst created the lifecycle lock"

# A live marker owner means another package operation is active.
sleep 30 &
live_pid=$!
printf 'package=edgeos-frr-runtime\noperation=install\npid=%s\n' "$live_pid" >"$marker"
run_init preinst upgrade
[ $? -ne 0 ] && ok || bad "live marker owner blocks a package operation"
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true
printf 'package=edgeos-frr-runtime\noperation=install\npid=999999\n' >"$marker"
run_init preinst upgrade
[ $? -eq 0 ] && ok || bad "stale marker is replaced by a new operation"

# Consumer activation is blocked while the package marker exists.
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance blocked --runtime-prefix "$PREFIX" \
        -- /bin/true >/dev/null 2>"$TMP/err"; then
    bad "consumer activation is blocked by the marker"
else
    ok
fi

# postinst configure releases the marker.
run_init postinst configure
[ $? -eq 0 ] && ok || bad "postinst configure succeeds"
[ ! -e "$marker" ] && ok || bad "postinst configure removed the marker"

# An active consumer prevents a package operation.
EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance active --runtime-prefix "$PREFIX" \
    -- /bin/sleep 30 >/dev/null 2>"$TMP/err" &
active_pid=$!
for _ in $(seq 1 50); do
    [ -e "$RUNDIR/.lifecycle.consumers/active.active/record" ] && break
    sleep 0.05
done
run_init prerm remove
[ $? -ne 0 ] && ok || bad "prerm remove refused while a consumer is active"
run_init preinst upgrade
[ $? -ne 0 ] && ok || bad "preinst upgrade refused while a consumer is active"
run_init postinst configure
[ $? -ne 0 ] && ok || bad "postinst configure refused while a consumer is active"

# A duplicate instance is refused, a distinct instance is allowed.
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance active --runtime-prefix "$PREFIX" \
        -- /bin/true >/dev/null 2>"$TMP/err"; then
    bad "duplicate instance is refused"
else
    ok
fi
EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance other --runtime-prefix "$PREFIX" \
    -- /bin/true >/dev/null 2>"$TMP/err" &&
    ok || bad "distinct instance shares the runtime"
kill -TERM "$active_pid" 2>/dev/null || true
wait "$active_pid" 2>/dev/null || true
for _ in $(seq 1 100); do
    flock -n -x "$lock" true 2>/dev/null && break
    sleep 0.05
done
for _ in $(seq 1 100); do
    [ ! -e "$RUNDIR/.lifecycle.consumers/active.active" ] && break
    sleep 0.05
done
[ ! -e "$RUNDIR/.lifecycle.consumers/active.active" ] &&
    ok || bad "supervisor cleanup removed the activation record"

# A stale activation directory is recovered after its PID is gone.
mkdir -p "$RUNDIR/.lifecycle.consumers/stale.active"
printf 'pid=999999\n' >"$RUNDIR/.lifecycle.consumers/stale.active/record"
EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --instance stale --runtime-prefix "$PREFIX" \
    -- /bin/true >/dev/null 2>"$TMP/err" &&
    ok || bad "stale activation directory is recovered"

# Stale package marker recovery is explicit and lock-protected.
printf 'package=edgeos-frr-runtime\noperation=install\npid=999999\n' >"$marker"
EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --recover >/dev/null 2>"$TMP/err" &&
    ok || bad "--recover clears a stale marker"
[ ! -e "$marker" ] && ok || bad "--recover removed the marker"

printf 'package=edgeos-frr-runtime\noperation=install\npid=999999\n' >"$marker"
sleep 30 &
live_pid=$!
printf 'package=edgeos-frr-runtime\noperation=install\npid=%s\n' "$live_pid" >"$marker"
if EDGEOS_FRR_ROOT="$ROOTFS" "$HELPER" --recover >/dev/null 2>"$TMP/err"; then
    bad "--recover refuses a live marker owner"
else
    ok
fi
kill "$live_pid" 2>/dev/null || true
wait "$live_pid" 2>/dev/null || true

# postrm abort-upgrade releases the guard.
printf 'package=edgeos-frr-runtime\noperation=upgrade\npid=999999\n' >"$marker"
run_init postrm abort-upgrade
[ $? -eq 0 ] && ok || bad "postrm abort-upgrade succeeds"
[ ! -e "$marker" ] && ok || bad "postrm abort-upgrade removed the marker"

# A failed postinst configure keeps the marker (fail closed).
printf 'package=edgeos-frr-runtime\noperation=install\npid=999999\n' >"$marker"
mv "$ROOTFS$PREFIX/share/edgeos-frr-runtime.manifest" "$TMP/manifest.saved"
run_init postinst configure
[ $? -ne 0 ] && ok || bad "postinst configure fails without the installed manifest"
[ -e "$marker" ] && ok || bad "failed postinst leaves the guard in place"
mv "$TMP/manifest.saved" "$ROOTFS$PREFIX/share/edgeos-frr-runtime.manifest"
run_init postinst configure
[ $? -eq 0 ] && ok || bad "postinst configure recovers after the manifest is restored"

# Purge removes only empty package runtime directories.
run_init postrm purge
[ $? -eq 0 ] && ok || bad "postrm purge succeeds"
[ -e "$RUNDIR/.lifecycle.lock" ] && ok || bad "postrm purge retained the stable lifecycle lock"
[ ! -d "$RUNDIR/frr" ] && [ ! -d "$RUNDIR/lib/frr" ] &&
    ok || bad "postrm purge removed empty instance directories"

echo "unit-frr-runtime: pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
