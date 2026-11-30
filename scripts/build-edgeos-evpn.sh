#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
#
# Build the optional edgeos-evpn binary package from the package subtree.
# The static edgeos-vxlan source, its canonical build script and its release
# validators are not touched.
#
# Usage: build-edgeos-evpn.sh [--source-rev REV] [--output-dir DIR] [--keep-source]

set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
SOURCE_REV=HEAD
OUTPUT_DIR=${BUILD_OUTPUT_DIR:-"$ROOT/../edgeos-evpn-build"}
KEEP_SOURCE=no

usage()
{
    cat <<'EOF'
Usage: build-edgeos-evpn.sh [options]

Options:
  --source-rev REV   Git revision to archive (default: HEAD)
  --output-dir DIR   Empty/absent output directory
  --keep-source      Keep the materialized and normalized source tree
  -h, --help         Show this help
EOF
}

fail()
{
    echo "ERROR: $*" >&2
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --source-rev) SOURCE_REV=$2; shift 2 ;;
        --output-dir) OUTPUT_DIR=$2; shift 2 ;;
        --keep-source) KEEP_SOURCE=yes; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

for cmd in git tar find touch dpkg-parsechangelog dpkg-buildpackage sha256sum awk; do
    command -v "$cmd" >/dev/null 2>&1 || fail "required command not found: $cmd"
done

COMMIT=$(git -C "$ROOT" rev-parse --verify --quiet "${SOURCE_REV}^{commit}") ||
    fail "cannot resolve source revision: $SOURCE_REV"
if [ "$SOURCE_REV" = HEAD ]; then
    DIRTY=$(GIT_OPTIONAL_LOCKS=0 git -C "$ROOT" status --porcelain --untracked-files=no)
    [ -z "$DIRTY" ] ||
        fail "working tree has tracked changes; commit them or pass --source-rev"
fi

if [ -e "$OUTPUT_DIR" ]; then
    [ -d "$OUTPUT_DIR" ] || fail "output path is not a directory"
    [ -z "$(find "$OUTPUT_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ] ||
        fail "output directory is not empty: $OUTPUT_DIR"
else
    mkdir -p "$OUTPUT_DIR" || fail "cannot create output directory"
fi
OUTPUT_DIR=$(CDPATH='' cd -- "$OUTPUT_DIR" && pwd)
SRC=$OUTPUT_DIR/source
mkdir -p "$SRC"

ARCHIVE=$OUTPUT_DIR/source.tar
git -C "$ROOT" archive --format=tar "$COMMIT:packages/edgeos-evpn" >"$ARCHIVE" ||
    fail "cannot archive packages/edgeos-evpn at $COMMIT"
tar -xf "$ARCHIVE" -C "$SRC" || fail "cannot extract package source"
rm -f "$ARCHIVE"

[ -f "$SRC/debian/changelog" ] || fail "archived package source has no debian/changelog"
EPOCH=$(dpkg-parsechangelog -l "$SRC/debian/changelog" -S Timestamp) ||
    fail "cannot derive SOURCE_DATE_EPOCH"
VERSION=$(dpkg-parsechangelog -l "$SRC/debian/changelog" -S Version) ||
    fail "cannot read package version"
case "$EPOCH" in ''|*[!0-9]*) fail "invalid changelog timestamp" ;; esac
[ -z "${SOURCE_DATE_EPOCH:-}" ] || [ "$SOURCE_DATE_EPOCH" = "$EPOCH" ] ||
    fail "SOURCE_DATE_EPOCH differs from the changelog timestamp"
find "$SRC" \( -type f -o -type l \) -exec touch -h -d "@$EPOCH" {} + ||
    fail "cannot normalize file timestamps"
find "$SRC" -type d -exec touch -h -d "@$EPOCH" {} + ||
    fail "cannot normalize directory timestamps"

echo "Source commit:     $COMMIT"
echo "Package version:   $VERSION"
echo "SOURCE_DATE_EPOCH: $EPOCH"
(
    umask 0022
    cd "$SRC"
    export LC_ALL=C LANG=C TZ=UTC SOURCE_DATE_EPOCH="$EPOCH"
    dpkg-buildpackage -us -uc -b
) || fail "package build failed"

DEB="edgeos-evpn_${VERSION}_all.deb"
[ -f "$OUTPUT_DIR/$DEB" ] || fail "expected package not produced: $OUTPUT_DIR/$DEB"
(
    cd "$OUTPUT_DIR"
    : >SHA256SUMS
    for f in "$DEB" edgeos-evpn_"${VERSION}"_*.buildinfo edgeos-evpn_"${VERSION}"_*.changes; do
        [ -f "$f" ] || continue
        sha256sum -- "$f" >>SHA256SUMS
    done
)

if [ "$KEEP_SOURCE" = no ]; then
    rm -rf "$SRC"
fi
echo
echo "edgeos-evpn package built: $OUTPUT_DIR/$DEB"
sha256sum "$OUTPUT_DIR/$DEB" | awk '{print "SHA256: "$1}'
