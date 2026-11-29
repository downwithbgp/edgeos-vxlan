# Reproducible off-device FRR lab image for the IPv6 EVPN reference fabric.
#
# This image is research infrastructure only.  It pins the base image, libyang
# and FRR source revisions; it is not an EdgeOS package and makes no claim about
# MIPS target compatibility.
#
# FRR 10.7.1 is the current stable release in the 10.x line and contains the
# 10.6 IPv6 VTEP work plus subsequent fixes.  libyang 3.13.6 is the version
# recommended by FRR 10.7.1's build documentation.  ENABLE_LYD_PRIV is required
# by FRR's configure.ac.
#
# Build:
#   docker build -t evpn-frr-lab:10.7.1 test/research/frr-lab
#
# The image runs FRR daemons as root because the lab uses one private network
# namespace per VTEP and does not install file capabilities.  That is a lab
# choice, not a deployment recommendation.

FROM ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b

LABEL org.opencontainers.image.title="edgeos-vxlan IPv6 EVPN FRR lab"
LABEL org.opencontainers.image.description="Pinned FRR + libyang reference environment for isolated IPv6 EVPN experiments"

ENV DEBIAN_FRONTEND=noninteractive

ARG LIBYANG_TAG=v3.13.6
ARG LIBYANG_COMMIT=c2ddd01b9b810a30d6a7d6749a3bc9adeb7b01fb
ARG FRR_TAG=frr-10.7.1
ARG FRR_COMMIT=f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1

RUN echo 'wireshark-common wireshark-common/install-setuid boolean false' \
        | debconf-set-selections \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        git \
        build-essential \
        autoconf \
        automake \
        libtool \
        pkg-config \
        bison \
        flex \
        cmake \
        ninja-build \
        libpcre2-dev \
        libreadline-dev \
        libjson-c-dev \
        libcap-dev \
        libelf-dev \
        libsystemd-dev \
        protobuf-c-compiler \
        libprotobuf-c-dev \
        python3 \
        python3-dev \
        iproute2 \
        iputils-ping \
        tcpdump \
        tshark \
        strace \
        procps \
        psmisc \
        kmod \
    && rm -rf /var/lib/apt/lists/*

# libyang is not new enough in the Ubuntu 24.04 archive (2.1.x), so build the
# pinned release that FRR 10.7.1 documents.  LYD_PRIV is mandatory.
RUN git clone --depth 1 --branch "${LIBYANG_TAG}" \
        https://github.com/CESNET/libyang.git /src/libyang \
    && cd /src/libyang \
    && test "$(git rev-parse HEAD)" = "${LIBYANG_COMMIT}" \
    && cmake -S . -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/usr \
        -DENABLE_LYD_PRIV=ON \
    && cmake --build build -j"$(nproc)" \
    && cmake --install build \
    && rm -rf /src/libyang

# Only the daemons required by the reference fabric are built.  mgmtd and
# watchfrr are disabled because the harness starts and stops each daemon
# explicitly; docs and optional protocol daemons are omitted to keep the image
# and build time bounded.
RUN git clone --depth 1 --branch "${FRR_TAG}" \
        https://github.com/FRRouting/frr.git /src/frr \
    && cd /src/frr \
    && test "$(git rev-parse HEAD)" = "${FRR_COMMIT}" \
    && ./bootstrap.sh \
    && ./configure \
        --prefix=/usr \
        --sysconfdir=/etc/frr \
        --localstatedir=/var \
        --sbindir=/usr/lib/frr \
        --libdir=/usr/lib/x86_64-linux-gnu \
        --enable-user=root \
        --enable-group=root \
        --disable-doc \
        --disable-watchfrr \
        --disable-mgmtd \
        --disable-ospfapi \
        --disable-ospfd \
        --disable-ospf6d \
        --disable-ripd \
        --disable-ripngd \
        --disable-isisd \
        --disable-pimd \
        --disable-pbrd \
        --disable-nhrpd \
        --disable-ldpd \
        --disable-eigrpd \
        --disable-babeld \
        --disable-vrrpd \
        --disable-bfdd \
        --disable-pathd \
        --disable-fabricd \
    && make -j"$(nproc)" \
    && make install \
    && rm -rf /src/frr

RUN mkdir -p /var/run/frr /var/log/frr \
    && ldconfig

WORKDIR /work
