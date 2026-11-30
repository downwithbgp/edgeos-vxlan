# Pinned cross-build environment for edgeos-frr-runtime.
#
# The base image is the Debian 9.13 mipsel cross environment that was used for
# the Phase IV/VI research build.  It is digest-pinned: the tag is only a
# readability aid.  `inputs.conf` records the same digest and the build checks
# both before running.
#
# The build does not install packages from the network.  Every source archive
# is mounted read-only from the pinned input cache and verified by SHA-256.
FROM lochnair/debian-crossenv:mipsel@sha256:91cbaa3d5fbacdc69c848a5b9e5b66c38204f94fad3fb65746a09e473af5bc40

LABEL org.opencontainers.image.title="edgeos-frr-runtime cross-build environment"
LABEL org.opencontainers.image.description="Debian 9.13 mipsel cross environment for FRR 10.7.1"
LABEL org.opencontainers.image.source="https://github.com/downwithbgp/edgeos-vxlan"
LABEL org.opencontainers.image.version="debian-9.13-gcc-6.3.0-binutils-2.28"

ENV DEBIAN_FRONTEND=noninteractive
ENV LC_ALL=C
ENV LANG=C
ENV TZ=UTC

WORKDIR /build
