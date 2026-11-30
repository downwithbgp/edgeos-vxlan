#!/bin/bash
# shellcheck disable=SC1091,SC2015,SC2094
# Build the edgeos-frr-runtime Debian package from pinned inputs.
#
# Usage:
#   build-frr-runtime.sh --source-cache DIR --output-dir DIR [options]
#
# The source revision is materialized with `git archive`; the build runs in
# the digest-pinned cross environment with no network access.  The output
# directory receives the .deb, the runtime and payload manifests, the
# license inventory, the corresponding-source archive and SHA256SUMS.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="$ROOT/build/frr-runtime"
. "$BUILD_DIR/lib.sh"

SOURCE_CACHE=
OUTPUT_DIR=
SOURCE_REV=HEAD
KEEP_WORK=no
IMAGE=
CONTAINER_NAME=

usage()
{
    cat <<'EOF'
Usage: build-frr-runtime.sh --source-cache DIR --output-dir DIR [options]

Options:
  --source-cache DIR   Directory containing the pinned source archives
  --output-dir DIR     Empty/absent artifact directory
  --source-rev REV     Git revision to archive (default: HEAD)
  --image REF          Override the digest-pinned build image
  --keep-work          Keep the container work directory under the output
  -h, --help           Show this help
EOF
}

fail()
{
    frr_die "$*"
}

while [ $# -gt 0 ]; do
    case "$1" in
        --source-cache)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            SOURCE_CACHE=$2
            shift 2
            ;;
        --output-dir)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            OUTPUT_DIR=$2
            shift 2
            ;;
        --source-rev)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            SOURCE_REV=$2
            shift 2
            ;;
        --image)
            [ $# -ge 2 ] || { usage >&2; exit 2; }
            IMAGE=$2
            shift 2
            ;;
        --keep-work)
            KEEP_WORK=yes
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
done

[ -n "$SOURCE_CACHE" ] || { usage >&2; exit 2; }
[ -n "$OUTPUT_DIR" ] || { usage >&2; exit 2; }
[ -d "$SOURCE_CACHE" ] || fail "source cache does not exist: $SOURCE_CACHE"
SOURCE_CACHE=$(cd "$SOURCE_CACHE" && pwd)

frr_require_commands git tar sha256sum dpkg-deb docker awk sed find sort

frr_inputs_validate "$BUILD_DIR/inputs.conf"
PACKAGE_NAME=$(frr_input_get package-name)
PACKAGE_VERSION=$(frr_input_get package-version)
FRR_VERSION=$(frr_input_get frr-version)
PREFIX=$(frr_input_get runtime-prefix)
EPOCH=$(frr_input_get source-date-epoch)
IMAGE=${IMAGE:-$(frr_input_get toolchain-image)}
EXPECTED_IMAGE_DIGEST=$(frr_input_get toolchain-image-digest)
EXPECTED_DEB="${PACKAGE_NAME}_${PACKAGE_VERSION}_mipsel.deb"

case "$EPOCH" in
    ''|*[!0-9]*) fail "invalid source-date-epoch: $EPOCH" ;;
esac

# The Dockerfile and the input manifest must agree on the pinned image.
DOCKERFILE_FROM=$(sed -n 's/^FROM //p' "$BUILD_DIR/Dockerfile" | head -1)
[ "$DOCKERFILE_FROM" = "$(frr_input_get toolchain-image)" ] ||
    fail "Dockerfile FROM ($DOCKERFILE_FROM) does not match toolchain-image"

# Verify every source archive before any build work.
frr_verify_sources "$BUILD_DIR/sources.sha256" "$SOURCE_CACHE"
[ -d "$SOURCE_CACHE/build-tools" ] ||
    fail "source cache has no build-tools directory: $SOURCE_CACHE/build-tools"
frr_verify_sources "$BUILD_DIR/build-tools.sha256" "$SOURCE_CACHE/build-tools"

# The image must already be present; do not pull a floating tag.
docker image inspect "$IMAGE" >/dev/null 2>&1 ||
    fail "build image is not present: $IMAGE (pull the digest-pinned image explicitly)"
DOCKER_DIGESTS=$(docker image inspect "$IMAGE" --format '{{json .RepoDigests}}')
case "$DOCKER_DIGESTS" in
    *"$EXPECTED_IMAGE_DIGEST"*) ;;
    *) fail "local image $IMAGE does not carry digest $EXPECTED_IMAGE_DIGEST" ;;
esac

if [ -e "$OUTPUT_DIR" ]; then
    [ -d "$OUTPUT_DIR" ] || fail "output path is not a directory: $OUTPUT_DIR"
    [ -z "$(find "$OUTPUT_DIR" -mindepth 1 -maxdepth 1 -print -quit)" ] ||
        fail "output directory is not empty: $OUTPUT_DIR"
else
    mkdir -p "$OUTPUT_DIR" || fail "cannot create output directory: $OUTPUT_DIR"
fi
OUTPUT_DIR=$(cd "$OUTPUT_DIR" && pwd)

WORK_DIR="$OUTPUT_DIR/.work"
SRC_DIR="$OUTPUT_DIR/.source"
mkdir -p "$WORK_DIR" "$SRC_DIR"

COMMIT=$(git -C "$ROOT" rev-parse --verify --quiet "${SOURCE_REV}^{commit}") ||
    fail "cannot resolve source revision: $SOURCE_REV"
DIRTY=$(GIT_OPTIONAL_LOCKS=0 git -C "$ROOT" status --porcelain --untracked-files=no)
if [ -n "$DIRTY" ] && [ "$SOURCE_REV" = "HEAD" ]; then
    printf '%s\n' "$DIRTY" >&2
    fail "working tree has tracked changes; commit/stash them or pass --source-rev"
fi

echo "Source commit:     $COMMIT"
echo "Package:           $PACKAGE_NAME $PACKAGE_VERSION (mipsel)"
echo "FRR:               $FRR_VERSION"
echo "Runtime prefix:    $PREFIX"
echo "SOURCE_DATE_EPOCH: $EPOCH"
echo "Source cache:      $SOURCE_CACHE"
echo "Output:            $OUTPUT_DIR"

SOURCE_ARCHIVE="$OUTPUT_DIR/edgeos-vxlan-source_${COMMIT}.tar.gz"
git -C "$ROOT" archive --format=tar --prefix=source/ "$COMMIT" |
    gzip -n >"$SOURCE_ARCHIVE" ||
    fail "cannot materialize source archive"
tar -xf "$SOURCE_ARCHIVE" -C "$SRC_DIR" ||
    fail "cannot extract source archive"
SOURCE_ARCHIVE_SHA256=$(frr_sha256_file "$SOURCE_ARCHIVE")
printf '%s  %s\n' "$SOURCE_ARCHIVE_SHA256" "$(basename "$SOURCE_ARCHIVE")" \
    >"$OUTPUT_DIR/source-archive.sha256"

# Bind-mounted files created by the container are root-owned.  Hand them back
# to the invoking user at the end of the build.
HOST_UID=$(id -u)
HOST_GID=$(id -g)
CONTAINER_NAME="edgeos-frr-runtime-build-$$"
cleanup()
{
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT HUP INT TERM

echo "Building in $IMAGE ..."
docker run --rm --name "$CONTAINER_NAME" \
    --network none \
    --hostname edgeos-frr-build \
    --user 0:0 \
    --security-opt no-new-privileges \
    --env LC_ALL=C \
    --env LANG=C \
    --env TZ=UTC \
    --env "SOURCE_DATE_EPOCH=$EPOCH" \
    --env "FRR_RUNTIME_BUILD_DIR=/repo/build/frr-runtime" \
    --env "FRR_RUNTIME_SRC=/src" \
    --env "FRR_RUNTIME_WORK=/build" \
    --env "FRR_RUNTIME_OUT=/out" \
    --env "HOST_UID=$HOST_UID" \
    --env "HOST_GID=$HOST_GID" \
    -v "$SRC_DIR/source:/repo:ro" \
    -v "$SOURCE_CACHE:/src:ro" \
    -v "$WORK_DIR:/build:rw" \
    -v "$OUTPUT_DIR:/out:rw" \
    "$IMAGE" \
    /bin/bash /repo/build/frr-runtime/build-in-container.sh ||
    fail "container build failed; logs are under $WORK_DIR/logs"

[ -f "$OUTPUT_DIR/$EXPECTED_DEB" ] ||
    fail "expected package was not produced: $EXPECTED_DEB"

# Corresponding-source archive: pinned sources, build tools, product build
# scripts and the two local patches.
SOURCE_ARTIFACT="$OUTPUT_DIR/${PACKAGE_NAME}_${PACKAGE_VERSION}_corresponding-source.tar.gz"
"$BUILD_DIR/make-source-archive.sh" \
    --source-cache "$SOURCE_CACHE" \
    --repo-source "$SRC_DIR/source" \
    --output "$SOURCE_ARTIFACT" \
    --epoch "$EPOCH" >"$OUTPUT_DIR/corresponding-source.sha256" ||
    fail "cannot assemble the corresponding-source archive"

# The in-container build writes its evidence under /out/evidence.  Keep the
# build log after the work directory is removed.
if [ -f "$WORK_DIR/logs/build.log" ]; then
    mkdir -p "$OUTPUT_DIR/evidence"
    cp -a "$WORK_DIR/logs/." "$OUTPUT_DIR/evidence/" 2>/dev/null || true
fi

# Normalise output ownership (best effort; only files this script created).
chown -R "$HOST_UID:$HOST_GID" "$OUTPUT_DIR" 2>/dev/null || true

if [ "$KEEP_WORK" = "no" ]; then
    frr_safe_rm "$WORK_DIR"
    frr_safe_rm "$SRC_DIR"
else
    echo "Work directory kept: $WORK_DIR"
fi

(
    cd "$OUTPUT_DIR"
    find . -maxdepth 1 -type f ! -name SHA256SUMS -printf '%f\n' |
        LC_ALL=C sort |
        while IFS= read -r f; do sha256sum -- "$f"; done >SHA256SUMS
)

echo
echo "Build complete."
echo "Package: $(sha256sum "$OUTPUT_DIR/$EXPECTED_DEB")"
echo "Source:  $SOURCE_ARCHIVE_SHA256  $(basename "$SOURCE_ARCHIVE")"
echo "Output:  $OUTPUT_DIR"
