#!/bin/bash
# shellcheck disable=SC2015,SC2016,SC2181
# Target-compatible package lifecycle test for edgeos-frr-runtime.
#
# Runs inside a privileged container with a retained EdgeOS 3.0.1 rootfs.
# The rootfs is copied to a disposable directory, the actual .deb is
# installed with the target dpkg 1.18.25 under qemu-mipsel-static, and the
# package lifecycle is exercised.  No production router, host namespace or
# network is touched.
set -u

TARGET_ROOT=${TARGET_ROOT:-/target}
PACKAGE=${PACKAGE:-}
QEMU=${QEMU:-/qemu}
EVIDENCE_DIR=${EVIDENCE_DIR:-/evidence}
EXPECTED_VERSION=${EXPECTED_VERSION:-}
ROOT=${ROOT:-/work/target-root}
QEMU_IN_ROOT=/usr/bin/qemu-mipsel-static

PASS=0
FAIL=0
EVIDENCE="$EVIDENCE_DIR/target-lifecycle.txt"
mkdir -p "$EVIDENCE_DIR"
: >"$EVIDENCE"

ok() { PASS=$((PASS + 1)); printf 'PASS  %s\n' "$*" | tee -a "$EVIDENCE"; }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL  %s\n' "$*" | tee -a "$EVIDENCE"; }
info() { printf 'INFO  %s\n' "$*" | tee -a "$EVIDENCE"; }

fail_hard()
{
    bad "$*"
    printf 'RESULT=FAIL\n' >>"$EVIDENCE"
    exit 1
}

if [ -d "${TOOLS_DIR:-/tools}" ]; then
    dpkg --unpack "${TOOLS_DIR:-/tools}"/*.deb >/dev/null 2>&1 || true
    dpkg --configure -a >/dev/null 2>&1 || true
fi

[ -n "$PACKAGE" ] && [ -f "$PACKAGE" ] || fail_hard "package is missing: ${PACKAGE:-unset}"
[ -d "$TARGET_ROOT" ] || fail_hard "target rootfs is missing: $TARGET_ROOT"
[ -x "$QEMU" ] || fail_hard "qemu-mipsel-static is missing: $QEMU"
[ -x "$TARGET_ROOT/bin/sh" ] || fail_hard "target rootfs has no /bin/sh"
[ -f "$TARGET_ROOT/usr/bin/dpkg" ] || fail_hard "target rootfs has no dpkg"

PKG_BASENAME=$(basename "$PACKAGE")
PKG_SHA=$(sha256sum "$PACKAGE" | awk '{print $1}')
info "package=$PKG_BASENAME sha256=$PKG_SHA"
if [ -n "$EXPECTED_VERSION" ]; then
    PKG_VERSION=$EXPECTED_VERSION
else
    PKG_VERSION=$(dpkg-deb -f "$PACKAGE" Version)
fi
info "version=$PKG_VERSION"

# ---------------------------------------------------------------- fixture
info "copying the retained rootfs to $ROOT"
rm -rf "$ROOT"
mkdir -p "$ROOT"
cp -a "$TARGET_ROOT/." "$ROOT/" || fail_hard "cannot copy the target rootfs"
install -m 0755 "$QEMU" "$ROOT$QEMU_IN_ROOT" || fail_hard "cannot install qemu in the fixture"
mkdir -p "$ROOT/tmp" "$ROOT/run"
chmod 1777 "$ROOT/tmp"
install -m 0644 "$PACKAGE" "$ROOT/tmp/$PKG_BASENAME"

target_shell() # target_shell COMMAND...
{
    chroot "$ROOT" "$QEMU_IN_ROOT" /bin/sh -c "$*"
}

target_dpkg() # target_dpkg ARGS...
{
    chroot "$ROOT" "$QEMU_IN_ROOT" /usr/bin/dpkg "$@"
}

snapshot_stock()
{
    local p
    for p in \
        /usr/bin/vtysh \
        /usr/sbin/bgpd \
        /usr/sbin/zebra \
        /opt/vyatta/share/perl5/Vyatta/Interface.pm \
        /config/config.boot \
        /etc/version; do
        if [ -e "$ROOT$p" ]; then
            printf '%s  %s\n' "$(sha256sum "$ROOT$p" | awk '{print $1}')" "$p"
        else
            printf 'absent  %s\n' "$p"
        fi
    done
    for p in /usr/lib/frr /etc/frr /usr/lib/mipsel-linux-gnu/libfrr.so.0; do
        if [ -e "$ROOT$p" ]; then
            printf 'present  %s\n' "$p"
        else
            printf 'absent  %s\n' "$p"
        fi
    done
}

BASELINE="$EVIDENCE_DIR/stock-baseline.txt"
snapshot_stock >"$BASELINE"
if grep -q 'present  /usr/lib/frr\|present  /etc/frr\|present  /usr/lib/mipsel-linux-gnu/libfrr.so.0' "$BASELINE"; then
    bad "retained rootfs unexpectedly contains a stock FRR path"
else
    ok "retained rootfs has no stock FRR path"
fi

install_deb() # install_deb PATH
{
    target_dpkg --install "$1" >"$EVIDENCE_DIR/dpkg-install.log" 2>&1
}

# ------------------------------------------------------------ normal install
if install_deb "/tmp/$PKG_BASENAME"; then
    ok "dpkg install succeeds"
else
    cat "$EVIDENCE_DIR/dpkg-install.log" >>"$EVIDENCE"
    fail_hard "dpkg install failed"
fi
STATUS=$(target_dpkg -s edgeos-frr-runtime 2>/dev/null | sed -n 's/^Status: //p')
[ "$STATUS" = "install ok installed" ] && ok "package status is installed" ||
    bad "package status is '$STATUS'"
VERSION=$(target_dpkg -s edgeos-frr-runtime 2>/dev/null | sed -n 's/^Version: //p')
[ "$VERSION" = "$PKG_VERSION" ] && ok "installed version is $PKG_VERSION" ||
    bad "installed version is '$VERSION'"

LIST="$EVIDENCE_DIR/dpkg-file-list.txt"
target_dpkg -L edgeos-frr-runtime >"$LIST" 2>/dev/null
for f in \
    /usr/lib/edgeos-frr/current \
    /usr/lib/edgeos-frr/10.7.1/bin/mgmtd \
    /usr/lib/edgeos-frr/10.7.1/bin/zebra \
    /usr/lib/edgeos-frr/10.7.1/bin/bgpd \
    /usr/lib/edgeos-frr/10.7.1/bin/staticd \
    /usr/lib/edgeos-frr/10.7.1/bin/vtysh \
    /usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold \
    /usr/lib/edgeos-frr/10.7.1/share/edgeos-frr-runtime.manifest \
    /usr/share/doc/edgeos-frr-runtime/copyright; do
    grep -qxF "$f" "$LIST" && ok "installed file: $f" || bad "missing installed file: $f"
done

# No service, daemon, namespace or socket is created by installation.
if find "$ROOT/run/edgeos-frr" -mindepth 1 -maxdepth 1 ! -name '.lifecycle.lock' -print 2>/dev/null |
        grep -q .; then
    bad "installation created runtime state or an instance directory"
else
    ok "installation created no runtime instance state"
fi
if host_ps=$(ps -eo args= 2>/dev/null) && printf '%s\n' "$host_ps" | grep -q 'edgeos-frr/10.7.1/bin'; then
    bad "installation started a runtime daemon"
else
    ok "installation started no runtime daemon"
fi
if find "$ROOT/usr/lib/edgeos-frr" "$ROOT/usr/share/doc/edgeos-frr-runtime" \
        -name '*.service' -print 2>/dev/null | grep -q .; then
    bad "installation contains a service unit"
else
    ok "installation contains no service unit"
fi
if [ -e "$ROOT/var/run/frr" ] || [ -e "$ROOT/etc/frr" ] || [ -e "$ROOT/usr/lib/frr" ]; then
    bad "installation created a stock FRR path"
else
    ok "installation created no stock FRR path"
fi

AFTER="$EVIDENCE_DIR/stock-after-install.txt"
snapshot_stock >"$AFTER"
cmp -s "$BASELINE" "$AFTER" && ok "stock files and EdgeOS configuration unchanged" ||
    { bad "stock files changed during installation"; diff -u "$BASELINE" "$AFTER" >>"$EVIDENCE" || true; }

# Payload ownership and modes.
if find "$ROOT/usr/lib/edgeos-frr" \! -user root -print 2>/dev/null | grep -q .; then
    bad "runtime files are not root-owned"
else
    ok "runtime files are root-owned"
fi
if find "$ROOT/usr/lib/edgeos-frr" -type f -perm /022 -print 2>/dev/null | grep -q .; then
    bad "runtime files are group/other writable"
else
    ok "runtime files are not group/other writable"
fi

# ------------------------------------------------------ stale marker recovery
MARKER="$ROOT/run/edgeos-frr/.lifecycle.package"
if [ -e "$MARKER" ]; then
    bad "successful install left a lifecycle marker"
else
    ok "successful install released the lifecycle marker"
fi
printf 'package=edgeos-frr-runtime\noperation=install\npid=999999\n' >"$MARKER"
if target_shell '/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --instance stale --runtime-prefix /usr/lib/edgeos-frr/current -- /bin/true' \
        >/dev/null 2>&1; then
    bad "consumer started with a stale package marker"
else
    ok "consumer refused a stale package marker"
fi
if target_shell '/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --recover' >/dev/null 2>&1 &&
        [ ! -e "$MARKER" ]; then
    ok "explicit stale-marker recovery succeeds"
else
    bad "explicit stale-marker recovery failed"
fi

# --------------------------------------------------------------- reinstall
if install_deb "/tmp/$PKG_BASENAME"; then
    ok "reinstallation succeeds"
else
    bad "reinstallation failed"
fi

# Payload corruption is rejected before an instance starts.
cp "$ROOT/usr/lib/edgeos-frr/10.7.1/bin/zebra" "$EVIDENCE_DIR/zebra.bin"
printf 'corrupt\n' >>"$ROOT/usr/lib/edgeos-frr/10.7.1/bin/zebra"
if target_shell '/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --instance corrupt --runtime-prefix /usr/lib/edgeos-frr/current -- /bin/true' \
        >/dev/null 2>&1; then
    bad "corrupt installed payload was accepted"
else
    ok "corrupt installed payload is rejected"
fi
cp "$EVIDENCE_DIR/zebra.bin" "$ROOT/usr/lib/edgeos-frr/10.7.1/bin/zebra"
chmod 0755 "$ROOT/usr/lib/edgeos-frr/10.7.1/bin/zebra"

# -------------------------------------------------- active consumer protection
CONSUMER_LOG="$EVIDENCE_DIR/consumer.log"
chroot "$ROOT" "$QEMU_IN_ROOT" /bin/sh -c \
    '/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --instance evpn0 --runtime-prefix /usr/lib/edgeos-frr/current -- /bin/sleep 300' \
    >"$CONSUMER_LOG" 2>&1 &
consumer_pid=$!
# Payload verification runs under the shared lock before the activation
# record appears; under qemu-user it can take tens of seconds.
for _ in $(seq 1 2400); do
    [ -e "$ROOT/run/edgeos-frr/.lifecycle.consumers/evpn0.active/record" ] && break
    sleep 0.05
done
if [ -e "$ROOT/run/edgeos-frr/.lifecycle.consumers/evpn0.active/record" ]; then
    ok "consumer activation acquires the lifecycle lock"
else
    bad "consumer activation did not acquire the lifecycle lock"
    cat "$CONSUMER_LOG" >>"$EVIDENCE"
fi
if target_dpkg --remove edgeos-frr-runtime >"$EVIDENCE_DIR/dpkg-remove-active.log" 2>&1; then
    bad "removal was accepted while a consumer was active"
else
    ok "removal was refused while a consumer was active"
fi
STATUS=$(target_dpkg -s edgeos-frr-runtime 2>/dev/null | sed -n 's/^Status: //p')
case "$STATUS" in
    "install ok installed"|"deinstall ok installed")
        ok "package remains present after refused removal ($STATUS)" ;;
    *)
        bad "package state changed after refused removal: $STATUS" ;;
esac
[ -x "$ROOT/usr/lib/edgeos-frr/10.7.1/bin/zebra" ] &&
    ok "refused removal left the runtime payload in place" ||
    bad "refused removal removed the runtime payload"

kill -TERM "$consumer_pid" 2>/dev/null || true
wait "$consumer_pid" 2>/dev/null || true
for _ in $(seq 1 400); do
    [ ! -e "$ROOT/run/edgeos-frr/.lifecycle.consumers/evpn0.active" ] && break
    sleep 0.05
done
[ ! -e "$ROOT/run/edgeos-frr/.lifecycle.consumers/evpn0.active" ] &&
    ok "consumer shutdown released the activation record" ||
    bad "consumer shutdown left the activation record"

# A refused prerm leaves the package in dpkg's "deinstall" desired state.
# Once the consumer is gone, the removal must complete.
if target_dpkg --remove edgeos-frr-runtime >"$EVIDENCE_DIR/dpkg-remove-after-active.log" 2>&1; then
    ok "removal succeeds after the consumer stops"
else
    bad "removal failed after the consumer stopped"
    cat "$EVIDENCE_DIR/dpkg-remove-after-active.log" >>"$EVIDENCE"
fi
if target_dpkg --purge edgeos-frr-runtime >"$EVIDENCE_DIR/dpkg-purge-after-active.log" 2>&1; then
    ok "purge succeeds after the refused removal"
else
    bad "purge failed after the refused removal"
fi
if install_deb "/tmp/$PKG_BASENAME"; then
    ok "clean reinstallation restores the original version"
else
    bad "clean reinstallation failed"
fi

# ------------------------------------------------ dependent-package refusal
DUMMY_TREE="$EVIDENCE_DIR/dummy-evpn"
rm -rf "$DUMMY_TREE"
mkdir -p "$DUMMY_TREE/DEBIAN"
INSTALLED_VERSION=$(target_dpkg -s edgeos-frr-runtime 2>/dev/null | sed -n 's/^Version: //p')
cat >"$DUMMY_TREE/DEBIAN/control" <<EOF
Package: edgeos-evpn
Version: 0.0.1
Architecture: all
Maintainer: Test <test@example.invalid>
Depends: edgeos-frr-runtime (= $INSTALLED_VERSION)
Description: lifecycle test fixture for exact-dependency refusal
EOF
DUMMY="$EVIDENCE_DIR/edgeos-evpn_0.0.1_all.deb"
dpkg-deb -Zgzip --build "$DUMMY_TREE" "$DUMMY" >/dev/null 2>&1
if [ -f "$DUMMY" ]; then
    install -m 0644 "$DUMMY" "$ROOT/tmp/edgeos-evpn.deb"
    if target_dpkg --install /tmp/edgeos-evpn.deb >"$EVIDENCE_DIR/dpkg-dummy-install.log" 2>&1; then
        ok "dependent test package installs"
    else
        bad "dependent test package failed to install"
    fi
    if target_dpkg --remove edgeos-frr-runtime >"$EVIDENCE_DIR/dpkg-dependent-remove.log" 2>&1; then
        bad "runtime removal was accepted while a dependent package was installed"
    else
        ok "runtime removal refused by the exact package dependency"
    fi
    STATUS=$(target_dpkg -s edgeos-frr-runtime 2>/dev/null | sed -n 's/^Status: //p')
    case "$STATUS" in
        "install ok installed"|"deinstall ok installed")
            ok "runtime remains present after dependent refusal ($STATUS)" ;;
        *)
            bad "runtime state changed after dependent refusal: $STATUS" ;;
    esac
    [ -x "$ROOT/usr/lib/edgeos-frr/10.7.1/bin/zebra" ] &&
        ok "dependent refusal left the runtime payload in place" ||
        bad "dependent refusal removed the runtime payload"
    target_dpkg --remove edgeos-evpn >/dev/null 2>&1 || true
    # The refused removal leaves dpkg's desired state at "deinstall".  A
    # consumer must not start against a package that is marked for removal,
    # so restore the installed state before the upgrade checks.
    if target_dpkg --install "/tmp/$PKG_BASENAME" \
            >"$EVIDENCE_DIR/dpkg-restore-installed.log" 2>&1 &&
            [ "$(target_dpkg -s edgeos-frr-runtime 2>/dev/null |
                sed -n 's/^Status: //p')" = "install ok installed" ]; then
        ok "reinstallation restores the installed state after the dependent refusal"
    else
        bad "could not restore the installed state after the dependent refusal"
    fi
else
    bad "could not construct the dependent test package"
fi

# ---------------------------------------------------------------- upgrade
# A synthetic higher version with the same payload.  This exercises dpkg
# upgrade ordering and the preinst guard; it is not a release artifact.
UPGRADE_VERSION="${PKG_VERSION}+test1"
UPGRADE="$EVIDENCE_DIR/edgeos-frr-runtime_${UPGRADE_VERSION}_mipsel.deb"
UPGRADE_TREE="$EVIDENCE_DIR/upgrade-tree"
rm -rf "$UPGRADE_TREE"
mkdir -p "$UPGRADE_TREE"
dpkg-deb -x "$PACKAGE" "$UPGRADE_TREE"
mkdir -p "$UPGRADE_TREE/DEBIAN"
dpkg-deb -e "$PACKAGE" "$UPGRADE_TREE/DEBIAN"
sed -i "s/^Version: .*/Version: $UPGRADE_VERSION/" "$UPGRADE_TREE/DEBIAN/control"
dpkg-deb -Zgzip --build "$UPGRADE_TREE" "$UPGRADE" >/dev/null 2>&1 || true
if [ -f "$UPGRADE" ]; then
    install -m 0644 "$UPGRADE" "$ROOT/tmp/upgrade.deb"

    # An active consumer must also block an upgrade.
    chroot "$ROOT" "$QEMU_IN_ROOT" /bin/sh -c \
        '/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --instance upgrade0 --runtime-prefix /usr/lib/edgeos-frr/current -- /bin/sleep 300' \
        >"$EVIDENCE_DIR/consumer-upgrade.log" 2>&1 &
    upgrade_consumer_pid=$!
    for _ in $(seq 1 2400); do
        [ -e "$ROOT/run/edgeos-frr/.lifecycle.consumers/upgrade0.active/record" ] && break
        sleep 0.05
    done
    if target_dpkg --install /tmp/upgrade.deb >"$EVIDENCE_DIR/dpkg-upgrade-active.log" 2>&1; then
        bad "upgrade was accepted while a consumer was active"
    else
        ok "upgrade was refused while a consumer was active"
    fi
    VERSION=$(target_dpkg -s edgeos-frr-runtime 2>/dev/null | sed -n 's/^Version: //p')
    [ "$VERSION" = "$PKG_VERSION" ] &&
        ok "refused upgrade left the original version installed" ||
        bad "refused upgrade changed the version to '$VERSION'"
    kill -TERM "$upgrade_consumer_pid" 2>/dev/null || true
    wait "$upgrade_consumer_pid" 2>/dev/null || true
    for _ in $(seq 1 400); do
        [ ! -e "$ROOT/run/edgeos-frr/.lifecycle.consumers/upgrade0.active" ] && break
        sleep 0.05
    done

    if target_dpkg --install /tmp/upgrade.deb >"$EVIDENCE_DIR/dpkg-upgrade.log" 2>&1; then
        ok "inactive-runtime upgrade succeeds"
    else
        bad "inactive-runtime upgrade failed"
        cat "$EVIDENCE_DIR/dpkg-upgrade.log" >>"$EVIDENCE"
    fi
    VERSION=$(target_dpkg -s edgeos-frr-runtime 2>/dev/null | sed -n 's/^Version: //p')
    [ "$VERSION" = "$UPGRADE_VERSION" ] && ok "upgrade version is $UPGRADE_VERSION" ||
        bad "upgrade version is '$VERSION'"
else
    bad "could not construct the synthetic upgrade package"
fi

# --------------------------------------------------------------- removal/purge
if target_dpkg --remove edgeos-frr-runtime >"$EVIDENCE_DIR/dpkg-remove.log" 2>&1; then
    ok "inactive-runtime removal succeeds"
else
    bad "inactive-runtime removal failed"
    cat "$EVIDENCE_DIR/dpkg-remove.log" >>"$EVIDENCE"
fi
[ ! -e "$ROOT/usr/lib/edgeos-frr/10.7.1" ] && ok "removal deleted the runtime payload" ||
    bad "removal left the runtime payload"
[ -e "$ROOT/usr/bin/vtysh" ] && ok "stock vtysh remains after runtime removal" ||
    bad "stock vtysh is missing after runtime removal"
AFTER_REMOVE="$EVIDENCE_DIR/stock-after-remove.txt"
snapshot_stock >"$AFTER_REMOVE"
cmp -s "$BASELINE" "$AFTER_REMOVE" && ok "stock files unchanged after removal" ||
    { bad "stock files changed after removal"; diff -u "$BASELINE" "$AFTER_REMOVE" >>"$EVIDENCE" || true; }

if target_dpkg --purge edgeos-frr-runtime >"$EVIDENCE_DIR/dpkg-purge.log" 2>&1; then
    ok "purge succeeds"
else
    bad "purge failed"
    cat "$EVIDENCE_DIR/dpkg-purge.log" >>"$EVIDENCE"
fi
[ -e "$ROOT/run/edgeos-frr/.lifecycle.lock" ] &&
    ok "purge retained the stable lifecycle lock" ||
    bad "purge removed the lifecycle lock"
[ ! -d "$ROOT/run/edgeos-frr/frr" ] && [ ! -d "$ROOT/run/edgeos-frr/lib/frr" ] &&
    ok "purge removed empty instance directories" ||
    { bad "purge left instance directories"; find "$ROOT/run/edgeos-frr" >>"$EVIDENCE" 2>/dev/null || true; }

# ------------------------------------------ interrupted unpack / configure
if target_dpkg --unpack "/tmp/$PKG_BASENAME" >"$EVIDENCE_DIR/dpkg-unpack.log" 2>&1; then
    ok "interrupted installation: unpack stage succeeds"
else
    bad "interrupted installation: unpack stage failed"
fi
[ -e "$MARKER" ] && ok "unpack-only installation leaves the lifecycle marker" ||
    bad "unpack-only installation did not leave the lifecycle marker"
if target_shell '/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --instance interrupted --runtime-prefix /usr/lib/edgeos-frr/current -- /bin/true' \
        >/dev/null 2>&1; then
    bad "consumer started against an unpacked but unconfigured package"
else
    ok "consumer refused an unpacked but unconfigured package"
fi
if target_dpkg --configure -a >"$EVIDENCE_DIR/dpkg-configure.log" 2>&1; then
    ok "dpkg --configure -a completes the interrupted installation"
else
    bad "dpkg --configure -a failed"
fi
[ ! -e "$MARKER" ] && ok "completed configuration releases the marker" ||
    bad "completed configuration left the marker"
if target_shell '/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --instance recovered --runtime-prefix /usr/lib/edgeos-frr/current -- /bin/true' \
        >/dev/null 2>&1; then
    ok "consumer starts after the interrupted installation is repaired"
else
    bad "consumer cannot start after the interrupted installation is repaired"
fi
target_dpkg --purge edgeos-frr-runtime >/dev/null 2>&1 || true

printf '\nRESULT=%s\n' "$([ "$FAIL" -eq 0 ] && echo PASS || echo FAIL)" >>"$EVIDENCE"
printf 'PASS=%s FAIL=%s\n' "$PASS" "$FAIL" >>"$EVIDENCE"
info "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
