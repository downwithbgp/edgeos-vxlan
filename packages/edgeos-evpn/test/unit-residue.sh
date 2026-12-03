#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# shellcheck disable=SC1091,SC2034
# FRR pathspace cleanup must remove only the owned instance and preserve the
# shared runtime root, lifecycle records and foreign pathspaces.
set -u
SELF=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=lib.sh
. "$SELF/lib.sh"
SUITE_NAME=evpn-residue
SRC="$EVPN_TEST_SRC"
CASE="$EVPN_TEST_TMP/residue"
FRR="$CASE/frr"

mkdir -p "$FRR/evpn0" "$FRR/foreign0" "$FRR/.lifecycle.consumers" "$CASE/state"
: >"$FRR/evpn0/bgpd.vty"
: >"$FRR/evpn0/zebra.pid"
: >"$FRR/foreign0/keep"
: >"$FRR/.lifecycle.lock"
: >"$FRR/.lifecycle.consumers/evpn0.lock"

(
    EVPN_TEST_MODE=1
    EVPN_FRR_RUNTIME_ROOT="$FRR"
    EVPN_STATE_ROOT="$CASE/state"
    # shellcheck source=../src/evpn-common.sh
    . "$SRC/evpn-common.sh"
    evpn_frr_runtime_cleanup evpn0
)
expect_ok "the owned instance pathspace is removed" test ! -e "$FRR/evpn0"
expect_ok "a foreign pathspace is preserved" test -f "$FRR/foreign0/keep"
expect_ok "the shared runtime root is preserved" test -d "$FRR"
expect_ok "the shared lifecycle lock is preserved" test -f "$FRR/.lifecycle.lock"
expect_ok "the shared consumer records are preserved" \
    test -f "$FRR/.lifecycle.consumers/evpn0.lock"

if (
    EVPN_TEST_MODE=1
    EVPN_FRR_RUNTIME_ROOT="$FRR"
    . "$SRC/evpn-common.sh"
    evpn_frr_runtime_cleanup ../etc
); then
    bad "a non-instance name is refused"
else
    ok
fi
expect_ok "a refused name removes nothing" test -d "$FRR/foreign0"

# The package postrm must apply the same ownership rule under DPKG_ROOT.
ROOT="$CASE/root"
mkdir -p "$ROOT/run/edgeos-evpn" "$ROOT/run/edgeos-frr/frr/evpn0" \
    "$ROOT/run/edgeos-frr/frr/foreign0" "$ROOT/etc/edgeos-evpn"
: >"$ROOT/run/edgeos-evpn/state"
: >"$ROOT/run/edgeos-frr/frr/evpn0/bgpd.vty"
: >"$ROOT/run/edgeos-frr/frr/foreign0/keep"
mkdir -p "$CASE/bin"
cat >"$CASE/bin/ip" <<'EOS'
#!/bin/sh
exit 0
EOS
chmod +x "$CASE/bin/ip"
PATH="$CASE/bin:$PATH" DPKG_ROOT="$ROOT" \
    sh "$EVPN_TEST_ROOT/packages/edgeos-evpn/debian/edgeos-evpn.postrm" remove
expect_ok "postrm removes the owned runtime state" test ! -e "$ROOT/run/edgeos-evpn"
expect_ok "postrm removes the owned pathspace" test ! -e "$ROOT/run/edgeos-frr/frr/evpn0"
expect_ok "postrm preserves the foreign pathspace" \
    test -f "$ROOT/run/edgeos-frr/frr/foreign0/keep"
expect_ok "postrm preserves the shared runtime root" test -d "$ROOT/run/edgeos-frr/frr"

finish
