#!/bin/bash
# shellcheck disable=SC1091,SC2015
# Assemble the corresponding-source archive for edgeos-frr-runtime.
#
# Usage:
#   make-source-archive.sh --source-cache DIR --repo-source DIR --output FILE
#
# The archive contains the pinned upstream source archives, the build tools,
# the product build scripts and the two local patches.  It is reproducible:
# sorted tar members, normalised ownership and mtimes, gzip -n.
set -euo pipefail
umask 0022

BUILD=$(cd "$(dirname "$0")" && pwd)
. "$BUILD/lib.sh"

SOURCE_CACHE=
REPO_SOURCE=
OUTPUT=
EPOCH=

usage()
{
    cat <<'EOF'
Usage: make-source-archive.sh --source-cache DIR --repo-source DIR --output FILE
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --source-cache) SOURCE_CACHE=$2; shift 2 ;;
        --repo-source) REPO_SOURCE=$2; shift 2 ;;
        --output) OUTPUT=$2; shift 2 ;;
        --epoch) EPOCH=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

[ -n "$SOURCE_CACHE" ] && [ -d "$SOURCE_CACHE" ] || { usage >&2; exit 2; }
[ -n "$REPO_SOURCE" ] && [ -d "$REPO_SOURCE" ] || { usage >&2; exit 2; }
[ -n "$OUTPUT" ] || { usage >&2; exit 2; }
EPOCH=${EPOCH:-$(frr_input_get source-date-epoch)}
PACKAGE_NAME=$(frr_input_get package-name)
PACKAGE_VERSION=$(frr_input_get package-version)

frr_verify_sources "$BUILD/sources.sha256" "$SOURCE_CACHE"
[ -d "$SOURCE_CACHE/build-tools" ] ||
    frr_die "missing build-tools directory in the source cache"
frr_verify_sources "$BUILD/build-tools.sha256" "$SOURCE_CACHE/build-tools"

STAGE=$(mktemp -d "${TMPDIR:-/tmp}/edgeos-frr-source.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
TOP="$STAGE/${PACKAGE_NAME}_${PACKAGE_VERSION}"
mkdir -p "$TOP/sources/build-tools" "$TOP/build" "$TOP/scripts" "$TOP/test"

cp -a "$SOURCE_CACHE/build-tools/." "$TOP/sources/build-tools/"
for key in frr-archive pcre2-archive json-c-archive libyang-archive \
           ncurses-archive readline-archive host-python-archive host-cmake-archive; do
    name=$(frr_input_get "$key")
    cp -a "$SOURCE_CACHE/$name" "$TOP/sources/"
done
cp -a "$REPO_SOURCE/build/frr-runtime/." "$TOP/build/frr-runtime/"
cp -a "$REPO_SOURCE/scripts/build-frr-runtime.sh" "$TOP/scripts/"
cp -a "$REPO_SOURCE/scripts/verify-frr-runtime-reproducible.sh" "$TOP/scripts/"
cp -a "$REPO_SOURCE/test/unit-frr-runtime.sh" "$TOP/test/"
cp -a "$REPO_SOURCE/test/lib/frr-runtime-target-lifecycle.sh" "$TOP/test/"

cat >"$TOP/README.corresponding-source" <<EOF
Corresponding source for ${PACKAGE_NAME} ${PACKAGE_VERSION}
===============================================================

This archive contains the source code and build inputs used to produce the
${PACKAGE_NAME} Debian binary package.

Layout:
  sources/              Pinned upstream source archives
  sources/build-tools/  Pinned Debian 9 amd64 build-tool packages
  build/frr-runtime/    Product build scripts, packaging metadata, patches
  scripts/              Top-level build entry point
  test/                 Off-device contract and lifecycle tests
  SOURCE-MANIFEST.sha256  Digest of every file in this archive

FRR:
  version: $(frr_input_get frr-version)
  commit:  $(frr_input_get frr-commit)
  archive: $(frr_input_get frr-archive)
  patches:
    $(frr_input_get patch-0001)
    $(frr_input_get patch-0002)

Runtime component sources:
  libyang $(frr_input_get libyang-version)
  json-c  $(frr_input_get json-c-version)
  pcre2   $(frr_input_get pcre2-version)
  ncurses $(frr_input_get ncurses-version)
  readline $(frr_input_get readline-version)

Build-only host tools:
  Python $(frr_input_get host-python-version)
  CMake  $(frr_input_get host-cmake-version)
  Debian 9.13 mipsel cross toolchain packages (GCC $(frr_input_get toolchain-gcc-version),
  binutils $(frr_input_get toolchain-binutils-version), glibc sysroot
  $(frr_input_get toolchain-sysroot-glibc)) are part of the pinned build
  image, identified in build/frr-runtime/inputs.conf.

License texts and the component inventory are installed in the binary
package under /usr/lib/edgeos-frr/<version>/share/licenses and
/usr/share/doc/edgeos-frr-runtime.  The binary package's debian/copyright
is included in this archive under build/frr-runtime/debian/copyright.

This archive is not a release artifact.  No artifact is published by IX-B.
EOF

(
    cd "$TOP"
    find . -type f ! -name SOURCE-MANIFEST.sha256 -printf '%P\n' |
        LC_ALL=C sort |
        while IFS= read -r f; do sha256sum -- "$f"; done >"$TOP/SOURCE-MANIFEST.sha256"
)
find "$TOP" \( -type f -o -type l \) -exec touch -h -d "@$EPOCH" {} +
find "$TOP" -type d -exec touch -h -d "@$EPOCH" {} +

mkdir -p "$(dirname "$OUTPUT")"
tar --sort=name --mtime="@$EPOCH" --owner=0 --group=0 --numeric-owner \
    --format=gnu -cf - -C "$STAGE" "${PACKAGE_NAME}_${PACKAGE_VERSION}" |
    gzip -n >"$OUTPUT"
touch -d "@$EPOCH" "$OUTPUT"
printf '%s  %s\n' "$(sha256sum "$OUTPUT" | awk '{print $1}')" "$(basename "$OUTPUT")"
