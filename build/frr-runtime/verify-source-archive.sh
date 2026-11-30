#!/bin/bash
# shellcheck disable=SC1091,SC2015
# Verify the corresponding-source archive against the built package.
#
# Usage:
#   verify-source-archive.sh --package FILE --source-archive FILE \
#       --prefix /usr/lib/edgeos-frr/<version>
#
# Checks the source manifest, pinned component archives, downstream patches,
# build-input copy and license material.  It does not attempt a formal legal
# review.
set -euo pipefail
umask 0022

BUILD=$(cd "$(dirname "$0")" && pwd)
. "$BUILD/lib.sh"

PACKAGE=
ARCHIVE=
PREFIX=

usage()
{
    cat <<'EOF'
Usage: verify-source-archive.sh --package FILE --source-archive FILE \
       --prefix DIR
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --package) PACKAGE=$2; shift 2 ;;
        --source-archive) ARCHIVE=$2; shift 2 ;;
        --prefix) PREFIX=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

[ -n "$PACKAGE" ] && [ -f "$PACKAGE" ] || { usage >&2; exit 2; }
[ -n "$ARCHIVE" ] && [ -f "$ARCHIVE" ] || { usage >&2; exit 2; }
[ -n "$PREFIX" ] || { usage >&2; exit 2; }
PREFIX=${PREFIX%/}

WORK=$(mktemp -d "${TMPDIR:-/tmp}/edgeos-frr-source-check.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/package" "$WORK/source"
dpkg-deb -x "$PACKAGE" "$WORK/package"
tar -xzf "$ARCHIVE" -C "$WORK/source"

TOP=$(find "$WORK/source" -mindepth 1 -maxdepth 1 -type d | head -1)
[ -n "$TOP" ] || { echo "FAIL source archive has no top directory" >&2; exit 1; }

fail=0
ok() { printf 'PASS  %s\n' "$*"; }
bad() { printf 'FAIL  %s\n' "$*"; fail=$((fail + 1)); }

[ -f "$TOP/SOURCE-MANIFEST.sha256" ] ||
    { echo "FAIL source manifest missing" >&2; exit 1; }
( cd "$TOP" && sha256sum -c SOURCE-MANIFEST.sha256 --quiet ) &&
    ok "source archive member manifest" || bad "source archive member manifest"

# Package build-input copy must match the source archive's build inputs.
cmp -s "$WORK/package$PREFIX/share/build-inputs.conf" \
    "$TOP/build/frr-runtime/inputs.conf" &&
    ok "package build-input copy matches source archive" ||
    bad "package build-input copy differs from source archive"
cmp -s "$WORK/package$PREFIX/share/build-sources.sha256" \
    "$TOP/build/frr-runtime/sources.sha256" &&
    ok "package source digest manifest matches source archive" ||
    bad "package source digest manifest differs"

# Every pinned source archive is present with its expected digest.
while read -r digest name; do
    case "$digest" in ''|'#'*) continue ;; esac
    actual=$(sha256sum "$TOP/sources/$name" | awk '{print $1}') ||
        { bad "missing source archive: $name"; continue; }
    [ "$actual" = "$digest" ] &&
        ok "source archive: $name" || bad "source archive digest: $name"
done <"$BUILD/sources.sha256"

# Every downstream patch is present and matches the package manifest.
for p in 0001 0002; do
    name=$(frr_input_get "patch-$p")
    expected=$(frr_input_get "patch-$p-sha256")
    actual=$(sha256sum "$TOP/build/frr-runtime/patches/$(basename "$name")" |
        awk '{print $1}') || { bad "missing patch: $name"; continue; }
    [ "$actual" = "$expected" ] &&
        ok "downstream patch: $(basename "$name")" ||
        bad "downstream patch digest: $(basename "$name")"
    grep -q "patch-$p-sha256=$expected" \
        "$WORK/package$PREFIX/share/edgeos-frr-runtime.manifest" &&
        ok "package manifest patch identity: $p" ||
        bad "package manifest patch identity: $p"
done

# License material and the component inventory are present in both.
for f in frr-COPYING libyang-LICENSE json-c-COPYING pcre2-LICENCE \
         ncurses-COPYING readline-COPYING LICENSE-INVENTORY.txt; do
    [ -e "$WORK/package$PREFIX/share/licenses/$f" ] &&
        ok "package license material: $f" ||
        bad "package license material missing: $f"
done
[ -d "$WORK/package$PREFIX/share/licenses/frr" ] &&
    ok "full FRR license text set" || bad "FRR license text set missing"

# The package must not contain an ABI virtual-package declaration.
provides=$(dpkg-deb -f "$PACKAGE" Provides 2>/dev/null || true)
case "$provides" in
    *edgeos-frr-runtime-abi*) bad "premature ABI virtual package declaration" ;;
    *) ok "no premature ABI virtual package declaration" ;;
esac

printf '\nRESULT=%s\n' "$([ "$fail" -eq 0 ] && echo PASS || echo FAIL)"
[ "$fail" -eq 0 ]
