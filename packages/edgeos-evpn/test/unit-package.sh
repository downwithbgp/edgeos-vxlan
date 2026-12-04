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
expect_ok "package version is the corrective version" \
    test "$(dpkg-deb -f "$DEB" Version)" = 0.5.11+edgeos3.0.1.e50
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
# ProtectSystem=full makes /etc read-only on the target systemd 232.  The
# packaged guard unit must carry the narrow write exception for its persistent
# decision record, or the record silently never lands on the device.
mkdir -p "$BUILD/extract"
dpkg-deb -x "$DEB" "$BUILD/extract"
expect_ok "guard unit grants the persistent decision-log directory" \
    grep -qx 'ReadWritePaths=/etc/edgeos-evpn/evidence' \
    "$BUILD/extract/lib/systemd/system/edgeos-evpn-guard@.service"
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
STATE="$EVPN_TEST_TMP/state"
LOG="$EVPN_TEST_TMP/reconciler.log"
mkdir -p "$ROOT/opt/vyatta/sbin" "$ROOT/opt/edgeos-evpn/libexec" \
    "$ROOT/run/edgeos-frr" "$ROOT/run/edgeos-evpn/evpn0" \
    "$ROOT/config" "$ROOT/etc/edgeos-evpn" "$EVPN_TEST_TMP/bin" "$STATE"
printf 'protocols {\n}\n' >"$ROOT/config/config.boot"
chmod 600 "$ROOT/config/config.boot"
: >"$STATE/session-calls"
: >"$LOG"

# Target-faithful API fixture.  The session-bound verbs report the exact
# diagnostic seen on EdgeOS 3.0.1 outside a configuration session; the
# session-independent verbs are the supported read path used by the package.
cat >"$ROOT/opt/vyatta/sbin/my_cli_shell_api" <<'EOF'
#!/bin/sh
set -u
state=${EVPN_TEST_STATE:?}
cmd=${1:-}
shift || true
case "$cmd" in
    existsActive)
        if [ -n "${EVPN_TEST_ACTIVE_ERR:-}" ]; then
            printf '%s\n' "$EVPN_TEST_ACTIVE_ERR" >&2
            exit 2
        fi
        [ "${EVPN_TEST_ACTIVE:-0}" = 1 ] && exit 0
        exit 1
        ;;
    cfExists)
        file=${1:-}
        shift || true
        if [ -n "${EVPN_TEST_SAVED_ERR:-}" ]; then
            printf '%s\n' "$EVPN_TEST_SAVED_ERR" >&2
            exit 2
        fi
        [ -r "$file" ] || exit 1
        [ "${EVPN_TEST_SAVED:-0}" = 1 ] && exit 0
        exit 1
        ;;
    listActiveNodes)
        if [ -n "${EVPN_TEST_LIST_ERR:-}" ]; then
            printf '%s\n' "$EVPN_TEST_LIST_ERR" >&2
            exit 2
        fi
        [ -n "${EVPN_TEST_INSTANCES:-}" ] && printf '%s\n' "$EVPN_TEST_INSTANCES"
        exit 0
        ;;
    exists|returnValues|getSessionEnv|setupSession|teardownSession)
        printf '%s\n' "$cmd" >>"$state/session-calls"
        [ "$cmd" = exists ] && printf 'calling cfgPathExists() without config session\n' >&2
        [ "$cmd" = returnValues ] && printf 'calling cfgPathGetValues() without config session\n' >&2
        exit 1
        ;;
    *)
        exit 2
        ;;
esac
EOF
chmod +x "$ROOT/opt/vyatta/sbin/my_cli_shell_api"

cat >"$ROOT/opt/edgeos-evpn/libexec/evpn-reconcile" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"${EVPN_TEST_RECONCILER_LOG:-/dev/null}"
exit 0
EOF
chmod +x "$ROOT/opt/edgeos-evpn/libexec/evpn-reconcile"

cat >"$EVPN_TEST_TMP/bin/ip" <<'EOF'
#!/bin/sh
if [ "$*" = "netns list" ]; then
    if [ "${EVPN_TEST_IP_FAIL:-0}" = 1 ]; then
        printf 'simulated namespace enumeration failure\n' >&2
        exit 1
    fi
    [ "${EVPN_TEST_LIVE_NS:-0}" = 1 ] && printf 'evpn0\n'
    exit 0
fi
exit 1
EOF
chmod +x "$EVPN_TEST_TMP/bin/ip"

run_script() {
    env DPKG_ROOT="$ROOT" PATH="$EVPN_TEST_TMP/bin:$PATH" \
        EVPN_TEST_STATE="$STATE" \
        EVPN_TEST_RECONCILER_LOG="$LOG" \
        EVPN_TEST_ACTIVE="${EVPN_TEST_ACTIVE:-0}" \
        EVPN_TEST_SAVED="${EVPN_TEST_SAVED:-0}" \
        EVPN_TEST_INSTANCES="${EVPN_TEST_INSTANCES:-}" \
        EVPN_TEST_ACTIVE_ERR="${EVPN_TEST_ACTIVE_ERR:-}" \
        EVPN_TEST_SAVED_ERR="${EVPN_TEST_SAVED_ERR:-}" \
        EVPN_TEST_LIST_ERR="${EVPN_TEST_LIST_ERR:-}" \
        EVPN_TEST_LIVE_NS="${EVPN_TEST_LIVE_NS:-0}" \
        EVPN_TEST_IP_FAIL="${EVPN_TEST_IP_FAIL:-0}" \
        sh "$PKG/debian/edgeos-evpn.$1" "$2"
}

expect_refusal() {
    local desc=$1 want=$2
    shift 2
    local out rc=0
    out=$("$@" 2>&1) || rc=$?
    if [ "$rc" -eq 0 ]; then
        bad "$desc (unexpected success)"
        return
    fi
    if printf '%s' "$out" | grep -qF -- "$want"; then
        ok
    else
        bad "$desc (missing '$want'; got: $out)"
    fi
}

# Ordinary, unconfigured removal must work from a normal shell.
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=0 expect_ok \
    "prerm remove succeeds without a configuration session" run_script prerm remove
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=0 expect_ok \
    "prerm remove is repeatable" run_script prerm remove

EVPN_TEST_ACTIVE=1 expect_refusal \
    "prerm remove refuses a configured instance" 'still configured' run_script prerm remove
EVPN_TEST_ACTIVE=1 EVPN_TEST_LIVE_NS=0 expect_refusal \
    "prerm remove refuses a disabled-but-configured instance" 'still configured' run_script prerm remove
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=1 expect_refusal \
    "prerm remove refuses a saved startup configuration" 'saved configuration still contains' run_script prerm remove
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=0 EVPN_TEST_LIVE_NS=1 expect_refusal \
    "prerm remove refuses a live EVPN namespace" 'live EVPN namespace' run_script prerm remove
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=0 EVPN_TEST_IP_FAIL=1 expect_refusal \
    "prerm remove refuses on namespace enumeration failure" 'cannot verify live EVPN namespaces' run_script prerm remove

# A surviving runtime consumer holds the shared lifecycle lock.
: >"$ROOT/run/edgeos-frr/.lifecycle.lock"
flock -x "$ROOT/run/edgeos-frr/.lifecycle.lock" -c 'sleep 30' &
HOLDER=$!
for _ in $(seq 1 50); do
    flock -n -x "$ROOT/run/edgeos-frr/.lifecycle.lock" true 2>/dev/null || break
    sleep 0.1
done
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=0 expect_refusal \
    "prerm remove refuses a surviving runtime consumer" 'active FRR consumer' run_script prerm remove
kill "$HOLDER" 2>/dev/null || true
wait "$HOLDER" 2>/dev/null || true
rm -f "$ROOT/run/edgeos-frr/.lifecycle.lock"

# Missing API and API diagnostics are fail-closed, never absence.
chmod -x "$ROOT/opt/vyatta/sbin/my_cli_shell_api"
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=0 expect_refusal \
    "prerm remove refuses a missing configuration API" 'configuration API' run_script prerm remove
chmod +x "$ROOT/opt/vyatta/sbin/my_cli_shell_api"
EVPN_TEST_ACTIVE_ERR='simulated existsActive failure' expect_refusal \
    "prerm remove refuses an existsActive diagnostic" 'cannot verify the committed' run_script prerm remove
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED_ERR='simulated cfExists failure' expect_refusal \
    "prerm remove refuses a cfExists diagnostic" 'cannot verify the saved' run_script prerm remove
mv "$ROOT/config/config.boot" "$ROOT/config/config.boot.missing"
EVPN_TEST_ACTIVE=0 expect_refusal \
    "prerm remove refuses a missing saved configuration" 'saved configuration' run_script prerm remove
mv "$ROOT/config/config.boot.missing" "$ROOT/config/config.boot"

# An unrelated administrator session must not be adopted or modified.
mkdir -p "$ROOT/opt/vyatta/config"
printf '1234\n' >"$ROOT/opt/vyatta/config/.sid"
EVPN_TEST_ACTIVE=0 EVPN_TEST_SAVED=0 expect_ok \
    "prerm remove leaves an unrelated configuration session untouched" run_script prerm remove
expect_ok "administrator session marker unchanged" \
    test "$(cat "$ROOT/opt/vyatta/config/.sid")" = 1234

# Upgrade stop uses the session-independent active-node enumeration.
: >"$LOG"
EVPN_TEST_INSTANCES='evpn0 evpn1' expect_ok \
    "preinst upgrade stops every configured instance" run_script preinst upgrade
expect_ok "preinst upgrade stopped evpn0" grep -q 'stop evpn0' "$LOG"
expect_ok "preinst upgrade stopped evpn1" grep -q 'stop evpn1' "$LOG"
: >"$LOG"
EVPN_TEST_INSTANCES='' expect_ok \
    "preinst upgrade is inert without configured instances" run_script preinst upgrade
expect_ok "preinst upgrade made no stop call" bash -c "! grep -q 'stop ' '$LOG'"
EVPN_TEST_LIST_ERR='simulated list failure' expect_refusal \
    "preinst upgrade refuses an instance-query diagnostic" 'cannot enumerate configured instances' run_script preinst upgrade
chmod -x "$ROOT/opt/vyatta/sbin/my_cli_shell_api"
EVPN_TEST_INSTANCES='evpn0' expect_refusal \
    "preinst upgrade refuses a missing configuration API" 'configuration API' run_script preinst upgrade
chmod +x "$ROOT/opt/vyatta/sbin/my_cli_shell_api"

# Post-install refresh remains inert for an unmarked instance and refreshes a
# previously running instance through the reconciler.
: >"$LOG"
expect_ok "postinst configure is inert without a was-running marker" \
    run_script postinst configure
expect_ok "postinst created the inert qualification evidence directory" \
    test -d "$ROOT/etc/edgeos-evpn/evidence"
expect_ok "postinst did not create a qualification record" \
    test ! -e "$ROOT/etc/edgeos-evpn/bridge-preservation.qualified"
expect_ok "postinst did not start or refresh an unmarked instance" \
    bash -c "! grep -q 'package-refresh' '$LOG'"
printf 'running=1\n' >"$ROOT/run/edgeos-evpn/evpn0/package-was-running"
: >"$LOG"
expect_ok "postinst refreshes a previously running instance" \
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
EVPN_TEST_LIVE_NS=1 mkdir -p "$ROOT/run/edgeos-evpn/evpn0"
EVPN_TEST_LIVE_NS=1 expect_ok "postrm remove preserves state for a live namespace" run_script postrm remove
expect_ok "postrm remove retained the live runtime state" test -d "$ROOT/run/edgeos-evpn/evpn0"
EVPN_TEST_LIVE_NS=0 expect_ok "postrm purge removes the gate record" run_script postrm purge
expect_fail "postrm purge left the gate record" \
    test -e "$ROOT/etc/edgeos-evpn/bridge-preservation.qualified"
expect_ok "postrm purge preserved qualification evidence" \
    test -f "$ROOT/etc/edgeos-evpn/evidence/hw.txt"
expect_ok "postrm purge is repeatable" run_script postrm purge

# The corrected package must never invoke a session-bound verb or a session
# lifecycle operation on any of these paths.
expect_ok "no session-bound API calls or session lifecycle operations" \
    test ! -s "$STATE/session-calls"

finish
