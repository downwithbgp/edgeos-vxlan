#!/bin/bash
# shellcheck disable=SC2015,SC1091
# Run the package-installed off-device runtime qualification.
#
# Usage:
#   frr-runtime-qualify.sh --package FILE --target-root DIR --qemu PATH \
#       --gobgp-dir DIR [--evidence-dir DIR] [--image REF]
#
# The target rootfs and package are mounted read-only; the test copies the
# rootfs inside a disposable privileged container.  This is emulated target
# userspace and qemu control-plane evidence, not physical ER-X evidence.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD="$ROOT/build/frr-runtime"
. "$BUILD/lib.sh"

PACKAGE=
TARGET_ROOT=
QEMU=
GOBGP_DIR=
EVIDENCE_DIR=
IMAGE=
SOURCE_CACHE=

usage()
{
    cat <<'EOF'
Usage: frr-runtime-qualify.sh --package FILE --target-root DIR --qemu PATH \
       --gobgp-dir DIR [options]

Options:
  --package FILE       Built edgeos-frr-runtime .deb
  --target-root DIR    Retained EdgeOS 3.0.1 rootfs
  --qemu PATH          qemu-mipsel-static binary
  --gobgp-dir DIR      Directory with gobgpd and gobgp (independent peer)
  --evidence-dir DIR   Empty/absent evidence directory (default: mktemp)
  --image REF          Build image (default: the pinned inputs.conf image)
  --source-cache DIR   Pinned source cache containing build-tools/
  -h, --help           Show this help
EOF
}

fail()
{
    frr_die "$*"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --package) PACKAGE=$2; shift 2 ;;
        --target-root) TARGET_ROOT=$2; shift 2 ;;
        --qemu) QEMU=$2; shift 2 ;;
        --gobgp-dir) GOBGP_DIR=$2; shift 2 ;;
        --evidence-dir) EVIDENCE_DIR=$2; shift 2 ;;
        --image) IMAGE=$2; shift 2 ;;
        --source-cache) SOURCE_CACHE=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

[ -n "$PACKAGE" ] && [ -f "$PACKAGE" ] || { usage >&2; exit 2; }
[ -n "$TARGET_ROOT" ] && [ -d "$TARGET_ROOT" ] || { usage >&2; exit 2; }
[ -n "$QEMU" ] && [ -x "$QEMU" ] || { usage >&2; exit 2; }
[ -n "$GOBGP_DIR" ] && [ -x "$GOBGP_DIR/gobgpd" ] && [ -x "$GOBGP_DIR/gobgp" ] ||
    { usage >&2; exit 2; }
IMAGE=${IMAGE:-$(frr_input_get toolchain-image)}
[ -n "$SOURCE_CACHE" ] && [ -d "$SOURCE_CACHE/build-tools" ] ||
    fail "--source-cache with build-tools/ is required"
SOURCE_CACHE=$(cd "$SOURCE_CACHE" && pwd)
frr_verify_sources "$BUILD/build-tools.sha256" "$SOURCE_CACHE/build-tools"

PACKAGE=$(cd "$(dirname "$PACKAGE")" && pwd)/$(basename "$PACKAGE")
TARGET_ROOT=$(cd "$TARGET_ROOT" && pwd)
QEMU=$(cd "$(dirname "$QEMU")" && pwd)/$(basename "$QEMU")
GOBGP_DIR=$(cd "$GOBGP_DIR" && pwd)

if [ -z "$EVIDENCE_DIR" ]; then
    EVIDENCE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/edgeos-frr-runtime-qual.XXXXXX")
else
    if [ -e "$EVIDENCE_DIR" ]; then
        [ -d "$EVIDENCE_DIR" ] || fail "evidence path is not a directory"
        [ -z "$(find "$EVIDENCE_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ] ||
            fail "evidence directory is not empty: $EVIDENCE_DIR"
    else
        mkdir -p "$EVIDENCE_DIR"
    fi
fi
EVIDENCE_DIR=$(cd "$EVIDENCE_DIR" && pwd)

frr_require_commands docker sha256sum dpkg-deb

docker image inspect "$IMAGE" >/dev/null 2>&1 ||
    fail "build/test image is not present: $IMAGE"

CONTAINER_NAME="edgeos-frr-runtime-qual-$$"
cleanup()
{
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT HUP INT TERM

echo "Package:       $PACKAGE"
echo "Package SHA256:$(sha256sum "$PACKAGE" | awk '{print $1}')"
echo "Target rootfs: $TARGET_ROOT"
echo "QEMU:          $QEMU"
echo "GoBGP:         $GOBGP_DIR"
echo "Evidence:      $EVIDENCE_DIR"

docker run --rm --name "$CONTAINER_NAME" \
    --network none \
    --privileged \
    --hostname edgeos-frr-qual \
    --env TARGET_ROOT=/target \
    --env "PACKAGE=/packages/$(basename "$PACKAGE")" \
    --env QEMU=/qemu \
    --env GOBGP_DIR=/gobgp \
    --env EVIDENCE_DIR=/evidence \
    --env TOOLS_DIR=/tools \
    --env LC_ALL=C \
    --env LANG=C \
    --env TZ=UTC \
    -v "$TARGET_ROOT:/target:ro" \
    -v "$(dirname "$PACKAGE"):/packages:ro" \
    -v "$QEMU:/qemu:ro" \
    -v "$GOBGP_DIR:/gobgp:ro" \
    -v "$EVIDENCE_DIR:/evidence:rw" \
    -v "$SOURCE_CACHE/build-tools:/tools:ro" \
    -v "$ROOT:/repo:ro" \
    "$IMAGE" \
    /bin/bash /repo/test/lib/frr-runtime-qualify-inner.sh ||
    fail "runtime qualification failed; evidence: $EVIDENCE_DIR/runtime-qualification.txt"

echo
echo "Runtime qualification: PASS"
echo "Evidence: $EVIDENCE_DIR"
