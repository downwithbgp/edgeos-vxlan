#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# Debian package metadata, contents and maintainer-script fixture.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-package
PKG="$EVPN_TEST_ROOT/packages/edgeos-evpn"
BUILD="$EVPN_TEST_TMP/pkgbuild"
mkdir -p "$BUILD/edgeos-evpn"
cp -a "$PKG"/. "$BUILD/edgeos-evpn"

(
    cd "$BUILD/edgeos-evpn" || exit 1
    find . \( -type f -o -type l \) -exec touch -h -d '@1796067000' {} +
    find . -type d -exec touch -h -d '@1796067000' {} +
    LC_ALL=C LANG=C TZ=UTC SOURCE_DATE_EPOCH=1796067000 \
        dpkg-buildpackage -us -uc -b >/dev/null 2>&1
)
DEB=$(find "$BUILD" -maxdepth 1 -name 'edgeos-evpn_*_all.deb' -print -quit)
if [ -z "$DEB" ] || [ ! -f "$DEB" ]; then
    bad "package build produced no edgeos-evpn .deb"
    finish
    exit 1
fi
ok

expect_ok "package architecture is all" test "$(dpkg-deb -f "$DEB" Architecture)" = all
expect_ok "package version is the D2 corrective version" \
    test "$(dpkg-deb -f "$DEB" Version)" = 0.5.5+edgeos3.0.1.e50
deps=$(dpkg-deb -f "$DEB" Depends)
expect_ok "package depends on the exact static VXLAN package" \
    grep -q 'edgeos-vxlan (= 0.3.1+edgeos3.0.1.e50)' <<<"$deps"
expect_ok "package depends on the exact qualified FRR runtime" \
    grep -q 'edgeos-frr-runtime (= 10.7.1+edgeos3.0.1.e50-1)' <<<"$deps"
expect_ok "package declares the stock EdgeOS config dependency" \
    grep -q 'vyatta-cfg-system' <<<"$deps"
expect_ok "package depends on the qualified vendor iproute" \
    grep -q 'iproute (= 1:0.1.18+t5862411.er.3.0.1.7989d4f0)' <<<"$deps"
expect_ok "package does not require iproute2" \
    bash -c "! grep -q 'iproute2' <<<\"$deps\""

contents=$(dpkg-deb -c "$DEB")
for path in \
    opt/edgeos-evpn/libexec/evpn-common.sh \
    opt/edgeos-evpn/libexec/evpn-config.sh \
    opt/edgeos-evpn/libexec/evpn-reconcile \
    opt/edgeos-evpn/libexec/evpn-instance-run \
    opt/edgeos-evpn/libexec/evpn-guard \
    opt/edgeos-evpn/sbin/evpn-show \
    opt/vyatta/share/vyatta-cfg/templates/protocols/evpn/node.def \
    opt/vyatta/share/vyatta-op/templates/show/evpn/status/node.def \
    lib/systemd/system/edgeos-evpn@.service \
    lib/systemd/system/edgeos-evpn-guard@.service; do
    expect_ok "package contains $path" grep -q "$path" <<<"$contents"
done
expect_ok "package does not contain the static VXLAN reconciler" \
    bash -c "! grep -q 'vyatta-vxlan' <<<'$contents'"
expect_ok "package does not contain the static interfaces vxlan tree" \
    bash -c "! grep -q 'interfaces/vxlan' <<<'$contents'"
expect_ok "package exposes maintainer scripts" \
    test "$(dpkg-deb -I "$DEB" | grep -c 'preinst\|postinst\|prerm\|postrm')" -ge 4
scripts=$(dpkg-deb -I "$DEB")
expect_ok "maintainer scripts do not enable a generic service" \
    bash -c "! grep -q 'systemctl enable' <<<'$scripts'"

# ------------------------------------------------------ maintainer fixture
ROOT="$EVPN_TEST_TMP/root"
mkdir -p "$ROOT/opt/vyatta/sbin" "$ROOT/opt/edgeos-evpn/libexec" \
    "$ROOT/run/edgeos-evpn/evpn0" "$ROOT/etc/edgeos-evpn" "$EVPN_TEST_TMP/bin"
cat >"$ROOT/opt/vyatta/sbin/my_cli_shell_api" <<'EOF'
#!/bin/sh
case "$1" in
    exists)
        if [ "${EVPN_TEST_CONFIG:-0}" = 1 ]; then exit 0; fi
        exit 1
        ;;
    returnValues)
        if [ "${EVPN_TEST_CONFIG:-0}" = 1 ]; then echo evpn0; fi
        exit 0
        ;;
esac
exit 1
EOF
chmod +x "$ROOT/opt/vyatta/sbin/my_cli_shell_api"
cat >"$ROOT/opt/edgeos-evpn/libexec/evpn-reconcile" <<'EOF'
#!/bin/sh
echo "$*" >>"${EVPN_TEST_RECONCILER_LOG:-/dev/null}"
exit 0
EOF
chmod +x "$ROOT/opt/edgeos-evpn/libexec/evpn-reconcile"
cat >"$EVPN_TEST_TMP/bin/ip" <<'EOF'
#!/bin/sh
if [ "$*" = "netns list" ]; then
    [ "${EVPN_TEST_LIVE_NS:-0}" = 1 ] && echo evpn0
    exit 0
fi
exit 1
EOF
chmod +x "$EVPN_TEST_TMP/bin/ip"
LOG="$EVPN_TEST_TMP/reconciler.log"
: >"$LOG"

run_script() {
    env DPKG_ROOT="$ROOT" PATH="$EVPN_TEST_TMP/bin:$PATH" \
        EVPN_TEST_RECONCILER_LOG="$LOG" \
        EVPN_TEST_CONFIG="${EVPN_TEST_CONFIG:-0}" \
        EVPN_TEST_LIVE_NS="${EVPN_TEST_LIVE_NS:-0}" \
        sh "$PKG/debian/edgeos-evpn.$1" "$2"
}

EVPN_TEST_CONFIG=1 expect_fail "prerm remove refuses configured EVPN" run_script prerm remove
EVPN_TEST_CONFIG=0 EVPN_TEST_LIVE_NS=0 expect_ok \
    "prerm remove allows a stale state directory without a live namespace" run_script prerm remove
EVPN_TEST_CONFIG=0 EVPN_TEST_LIVE_NS=1 expect_fail \
    "prerm remove refuses a live EVPN namespace" run_script prerm remove
EVPN_TEST_CONFIG=1 EVPN_TEST_LIVE_NS=0 : >"$LOG"
EVPN_TEST_CONFIG=1 expect_ok "preinst upgrade stops a configured instance" run_script preinst upgrade
expect_ok "preinst upgrade called stop evpn0" grep -q 'stop evpn0' "$LOG"

: >"$LOG"
EVPN_TEST_CONFIG=1 expect_ok "postinst configure is inert without a was-running marker" \
    run_script postinst configure
expect_ok "postinst created the inert qualification evidence directory" \
    test -d "$ROOT/etc/edgeos-evpn/evidence"
expect_ok "postinst did not create a qualification record" \
    test ! -e "$ROOT/etc/edgeos-evpn/bridge-preservation.qualified"
expect_ok "postinst did not start or refresh an unmarked instance" \
    bash -c "! grep -q 'package-refresh' '$LOG'"
printf 'running=1\n' >"$ROOT/run/edgeos-evpn/evpn0/package-was-running"
: >"$LOG"
EVPN_TEST_CONFIG=1 expect_ok "postinst refreshes a previously running instance" \
    run_script postinst configure
expect_ok "postinst called package-refresh evpn0" grep -q 'package-refresh evpn0' "$LOG"

# Only now create the qualification fixture: the postinst assertion above
# requires that the package itself did not create it.
printf 'gate\n' >"$ROOT/etc/edgeos-evpn/bridge-preservation.qualified"
printf 'hardware evidence\n' >"$ROOT/etc/edgeos-evpn/evidence/hw.txt"

EVPN_TEST_LIVE_NS=0 expect_ok "postrm remove clears runtime state" run_script postrm remove
expect_ok "postrm remove preserved the bridge gate record" \
    test -f "$ROOT/etc/edgeos-evpn/bridge-preservation.qualified"
expect_ok "postrm remove preserved qualification evidence" \
    test -f "$ROOT/etc/edgeos-evpn/evidence/hw.txt"
expect_fail "postrm remove cleared the runtime state directory" test -d "$ROOT/run/edgeos-evpn"
expect_ok "postrm purge removes the gate record" run_script postrm purge
expect_fail "postrm purge left the gate record" \
    test -e "$ROOT/etc/edgeos-evpn/bridge-preservation.qualified"
expect_ok "postrm purge preserved qualification evidence" \
    test -f "$ROOT/etc/edgeos-evpn/evidence/hw.txt"

finish
