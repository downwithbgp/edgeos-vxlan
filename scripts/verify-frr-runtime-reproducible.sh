#!/bin/bash
# shellcheck disable=SC1091,SC2015,SC2086
# Independent two-build reproducibility verification for edgeos-frr-runtime.
#
# Usage:
#   verify-frr-runtime-reproducible.sh --source-cache DIR [options]
#
# Runs the product build twice in different output directories and host
# environments, then compares the Debian package byte for byte and the
# extracted payload member by member.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="$ROOT/build/frr-runtime"
. "$BUILD_DIR/lib.sh"

SOURCE_CACHE=
WORK_DIR=
SOURCE_REV=HEAD
KEEP=no
SUCCESS=no

usage()
{
    cat <<'EOF'
Usage: verify-frr-runtime-reproducible.sh --source-cache DIR [options]

Options:
  --source-cache DIR   Pinned source cache
  --work-dir DIR       Empty/absent working directory (default: mktemp)
  --source-rev REV     Git revision to build (default: HEAD)
  --keep               Keep the work directory and logs
  -h, --help           Show this help
EOF
}

fail()
{
    frr_die "$*"
}

cleanup()
{
    if [ "$SUCCESS" = "yes" ] && [ "$KEEP" = "no" ] && [ -n "$WORK_DIR" ]; then
        rm -rf "$WORK_DIR"
    fi
}
trap cleanup EXIT HUP INT TERM

while [ $# -gt 0 ]; do
    case "$1" in
        --source-cache) SOURCE_CACHE=$2; shift 2 ;;
        --work-dir) WORK_DIR=$2; shift 2 ;;
        --source-rev) SOURCE_REV=$2; shift 2 ;;
        --keep) KEEP=yes; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

[ -n "$SOURCE_CACHE" ] && [ -d "$SOURCE_CACHE" ] || { usage >&2; exit 2; }
SOURCE_CACHE=$(cd "$SOURCE_CACHE" && pwd)

frr_require_commands cmp find sha256sum dpkg-deb tar diff

if [ -n "$WORK_DIR" ]; then
    if [ -e "$WORK_DIR" ]; then
        [ -d "$WORK_DIR" ] || fail "work path is not a directory: $WORK_DIR"
        [ -z "$(find "$WORK_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ] ||
            fail "work directory is not empty: $WORK_DIR"
    else
        mkdir -p "$WORK_DIR"
    fi
    WORK_DIR=$(cd "$WORK_DIR" && pwd)
else
    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/edgeos-frr-runtime-repro.XXXXXX")
fi

OUT_A="$WORK_DIR/build-a"
OUT_B="$WORK_DIR/build-b"
mkdir -p "$OUT_A" "$OUT_B"

PACKAGE_VERSION=$(frr_input_get package-version)
DEB="edgeos-frr-runtime_${PACKAGE_VERSION}_mipsel.deb"

echo "Building A..."
(
    TZ=UTC LC_ALL=C LANG=C umask 0022
    export TZ LC_ALL LANG
    "$ROOT/scripts/build-frr-runtime.sh" \
        --source-cache "$SOURCE_CACHE" \
        --output-dir "$OUT_A" \
        --source-rev "$SOURCE_REV"
) >"$WORK_DIR/build-a.log" 2>&1 ||
    { cat "$WORK_DIR/build-a.log" >&2; fail "build A failed"; }

sleep 2

echo "Building B..."
(
    TZ=America/New_York LC_ALL=C.UTF-8 LANG=C.UTF-8 umask 0077
    export TZ LC_ALL LANG
    "$ROOT/scripts/build-frr-runtime.sh" \
        --source-cache "$SOURCE_CACHE" \
        --output-dir "$OUT_B" \
        --source-rev "$SOURCE_REV"
) >"$WORK_DIR/build-b.log" 2>&1 ||
    { cat "$WORK_DIR/build-b.log" >&2; fail "build B failed"; }

[ -f "$OUT_A/$DEB" ] && [ -f "$OUT_B/$DEB" ] ||
    fail "one build did not produce $DEB"

FAILED=0

compare_file() # compare_file NAME
{
    local name=$1
    if cmp -s "$OUT_A/$name" "$OUT_B/$name"; then
        echo "SAME: $name"
    else
        echo "DIFF: $name"
        FAILED=1
    fi
}

compare_file "$DEB"
compare_file "${DEB%.deb}.runtime.manifest"
compare_file "${DEB%.deb}.payload.manifest"
compare_file "${DEB%.deb}.package-files.manifest"
compare_file "${DEB%.deb}.license-inventory.txt"
compare_file "${DEB%.deb}.build-provenance.txt"
compare_file "edgeos-frr-runtime_${PACKAGE_VERSION}_corresponding-source.tar.gz"

# Byte difference diagnostics: compare the extracted data archive members.
if ! cmp -s "$OUT_A/$DEB" "$OUT_B/$DEB"; then
    for side in a b; do
        if [ "$side" = a ]; then base=$OUT_A; else base=$OUT_B; fi
        dpkg-deb --fsys-tarfile "$base/$DEB" \
            >"$WORK_DIR/$side-data.tar" 2>/dev/null || true
        tar --full-time -tvf "$WORK_DIR/$side-data.tar" >"$WORK_DIR/$side-data.list" 2>/dev/null || true
        dpkg-deb -I "$base/$DEB" >"$WORK_DIR/$side-control.txt" 2>/dev/null || true
    done
    diff -u "$WORK_DIR/a-data.list" "$WORK_DIR/b-data.list" >"$WORK_DIR/data-list.diff" || true
    diff -u "$WORK_DIR/a-control.txt" "$WORK_DIR/b-control.txt" >"$WORK_DIR/control.diff" || true
    echo "Payload member diagnostics: $WORK_DIR/data-list.diff"
    echo "Control diagnostics:        $WORK_DIR/control.diff"

    # Member contents (names, modes, sizes, hashes) independent of mtimes.
    for side in a b; do
        if [ "$side" = a ]; then base=$OUT_A; else base=$OUT_B; fi
        rm -rf "$WORK_DIR/extract-$side"
        mkdir -p "$WORK_DIR/extract-$side"
        dpkg-deb -x "$base/$DEB" "$WORK_DIR/extract-$side"
        (
            cd "$WORK_DIR/extract-$side"
            find . \( -type f -o -type l \) -printf '%m %y %P\n' | LC_ALL=C sort |
                while read -r mode type path; do
                    if [ "$type" = l ]; then
                        printf '%s symlink %s %s\n' "$mode" "$(readlink -- "$path")" "$path"
                    else
                        printf '%s file %s %s\n' "$mode" "$(sha256sum -- "$path" | awk '{print $1}')" "$path"
                    fi
                done
        ) >"$WORK_DIR/member-hashes-$side.txt"
    done
    if cmp -s "$WORK_DIR/member-hashes-a.txt" "$WORK_DIR/member-hashes-b.txt"; then
        echo "Payload member hashes are identical; the difference is in archive metadata."
    else
        echo "Payload member hashes differ:"
        diff -u "$WORK_DIR/member-hashes-a.txt" "$WORK_DIR/member-hashes-b.txt" |
            head -80 || true
        FAILED=1
    fi
fi

if [ "$FAILED" -ne 0 ]; then
    fail "reproducibility verification failed; work directory: $WORK_DIR"
fi

SUCCESS=yes

echo
echo "Reproducibility verification: PASS"
echo "Source revision: $SOURCE_REV"
echo "Package:         $(sha256sum "$OUT_A/$DEB")"
echo "Work directory:  $WORK_DIR"
