#!/usr/bin/env bash
# Build and identify the pinned FRR lab image.
#
# Usage:
#   test/research/frr-lab/build.sh [output-file]
#
# The output file (default: stdout) records the source pins, image identity,
# FRR versions and runtime tool versions.  No repository state outside the
# evidence file is modified.

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-}
IMAGE=${IMAGE:-evpn-frr-lab:10.7.1}
DOCKER=${DOCKER:-docker}

BASE_DIGEST=sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b
LIBYANG_TAG=v3.13.6
LIBYANG_COMMIT=c2ddd01b9b810a30d6a7d6749a3bc9adeb7b01fb
FRR_TAG=frr-10.7.1
FRR_COMMIT=f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1

"$DOCKER" build \
    --build-arg BASE_DIGEST="$BASE_DIGEST" \
    --build-arg LIBYANG_TAG="$LIBYANG_TAG" \
    --build-arg LIBYANG_COMMIT="$LIBYANG_COMMIT" \
    --build-arg FRR_TAG="$FRR_TAG" \
    --build-arg FRR_COMMIT="$FRR_COMMIT" \
    -t "$IMAGE" "$HERE"

IMAGE_ID=$("$DOCKER" image inspect "$IMAGE" --format '{{.Id}}')
IMAGE_DIGEST=$("$DOCKER" image inspect "$IMAGE" --format '{{if .RepoDigests}}{{index .RepoDigests 0}}{{else}}local-only{{end}}')

emit() {
    printf '%s\n' "$@"
}

report=$(
    {
        emit "image=$IMAGE"
        emit "image_id=$IMAGE_ID"
        emit "image_digest=$IMAGE_DIGEST"
        emit "base=ubuntu:24.04@$BASE_DIGEST"
        emit "libyang_tag=$LIBYANG_TAG"
        emit "libyang_commit=$LIBYANG_COMMIT"
        emit "frr_tag=$FRR_TAG"
        emit "frr_commit=$FRR_COMMIT"
        emit '--- FRR daemon versions ---'
        "$DOCKER" run --rm "$IMAGE" sh -c \
            '/usr/lib/frr/zebra -v; /usr/lib/frr/bgpd -v; /usr/bin/vtysh -v' 2>&1
        emit '--- tool versions ---'
        "$DOCKER" run --rm "$IMAGE" sh -c \
            'ip -V; tcpdump --version 2>&1 | head -1; tshark --version 2>&1 | head -1; python3 --version; uname -r' 2>&1
        emit '--- linked libraries (zebra) ---'
        "$DOCKER" run --rm "$IMAGE" sh -c 'ldd /usr/lib/frr/zebra' 2>&1
        emit '--- linked libraries (bgpd) ---'
        "$DOCKER" run --rm "$IMAGE" sh -c 'ldd /usr/lib/frr/bgpd' 2>&1
        emit '--- libyang pkg-config ---'
        "$DOCKER" run --rm "$IMAGE" sh -c 'pkg-config --modversion libyang; pkg-config --cflags --libs libyang' 2>&1
    } 2>&1
)

if [ -n "$OUT" ]; then
    printf '%s\n' "$report" > "$OUT"
    printf 'wrote %s\n' "$OUT"
else
    printf '%s\n' "$report"
fi
