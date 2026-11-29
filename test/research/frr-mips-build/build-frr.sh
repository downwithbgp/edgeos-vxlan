#!/bin/bash
# Configure and cross-build FRR 10.7.1 for mipsel.
#
# Modes:
#   EVPN_MIPS_BUILD_MODE=blocker  reproduce the upstream --disable-vtysh
#                                 failure (lib/vty.c VTYSH_READ/WRITE/SERV)
#   EVPN_MIPS_BUILD_MODE=vtysh    supported build with VTYSH enabled
#   EVPN_MIPS_BUILD_MODE=mgmtd    coherent VTYSH + MGMTd build
#
# EVPN_MIPS_PATCH_DIR may point at a directory of *.patch files to apply to
# the copied FRR source before bootstrap.  The mgmt_msg alignment patches in
# test/research/frr-mips-align/patches/ are an example.
#
# The supported build needs a host Python >= 3.8 for FRR's clippy/xref
# tooling; see build-host-python.sh.  It also needs readline/ncurses from
# build-deps.sh.
#
# Usage:
#   EVPN_FRR_SRC=/frr-src EVPN_MIPS_BUILD_MODE=vtysh ./build-frr.sh
#   EVPN_FRR_SRC=/frr-src EVPN_MIPS_BUILD_MODE=mgmtd \
#     EVPN_MIPS_PATCH_DIR=/path/to/patches ./build-frr.sh
set -euo pipefail

FRR_SRC=${EVPN_FRR_SRC:-/frr-src}
PREFIX=${EVPN_MIPS_PREFIX:-/usr/mipsel-linux-gnu}
WORK_DIR=${EVPN_MIPS_WORK_DIR:-/mips-build}
LOG_DIR=${EVPN_MIPS_LOG_DIR:-/mips-build/logs}
MODE=${EVPN_MIPS_BUILD_MODE:-vtysh}
PATCH_DIR=${EVPN_MIPS_PATCH_DIR:-}
DESTDIR=${EVPN_MIPS_DESTDIR:-}
PYTHON=${EVPN_MIPS_PYTHON:-/opt/python3.8/bin/python3}
PYTHON_PREFIX=${EVPN_MIPS_PYTHON_PREFIX:-/opt/python3.8}
TARGET=${EVPN_MIPS_TARGET:-mipsel-linux-gnu}
BUILD=x86_64-linux-gnu
PINNED_FRR_COMMIT=f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1
JOBS=${JOBS:-$(nproc)}

die() { printf 'build-frr: %s\n' "$*" >&2; exit 2; }

safe_rm() {
    local d=$1
    case "$d" in
        ""|"/"|"/."|".") die "refusing to remove unsafe path: '$d'" ;;
    esac
    [ "${d#/}" != "$d" ] || die "refusing to remove non-absolute path: '$d'"
    rm -rf -- "$d"
}

[ "$(id -u)" -eq 0 ] || die "run as root in the crossenv container"
[ -d "$FRR_SRC" ] || die "missing FRR source tree: $FRR_SRC"
[ "$(git -c safe.directory="$FRR_SRC" -C "$FRR_SRC" rev-parse HEAD 2>/dev/null)" = "$PINNED_FRR_COMMIT" ] ||
    die "FRR source is not at frr-10.7.1 ($PINNED_FRR_COMMIT)"
command -v "$TARGET-gcc" >/dev/null 2>&1 || die "missing $TARGET-gcc"
mkdir -p "$WORK_DIR" "$LOG_DIR"

SRC_COPY="$WORK_DIR/frr-src"
safe_rm "$SRC_COPY"
mkdir -p "$SRC_COPY"
cp -a "$FRR_SRC/." "$SRC_COPY/"
safe_rm "$SRC_COPY/.git"

if [ -n "$PATCH_DIR" ]; then
    [ -d "$PATCH_DIR" ] || die "missing EVPN_MIPS_PATCH_DIR: $PATCH_DIR"
    command -v patch >/dev/null 2>&1 || die "missing patch command"
    for p in "$PATCH_DIR"/*.patch; do
        [ -e "$p" ] || die "no *.patch files in $PATCH_DIR"
        printf 'applying %s\n' "$p"
        patch -p1 -d "$SRC_COPY" <"$p" || die "failed to apply $p"
    done
fi

if [ "$MODE" = "vtysh" ] || [ "$MODE" = "mgmtd" ]; then
    [ -x "$PYTHON" ] || die "missing host Python 3.8: $PYTHON (run build-host-python.sh)"
    "$PYTHON" -c 'import sys; assert sys.version_info >= (3, 8)' ||
        die "host Python at $PYTHON is older than 3.8"
    PYTHON_BIN_DIR=$(dirname "$PYTHON")
    export PATH="$PYTHON_BIN_DIR:$PATH"
    export PYTHON
    export LD_LIBRARY_PATH="$PYTHON_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

(
    cd "$SRC_COPY"
    ./bootstrap.sh
) >"$LOG_DIR/frr-bootstrap.log" 2>&1 || die "bootstrap failed; see $LOG_DIR/frr-bootstrap.log"

COMMON_ARGS=(
    --host="$TARGET" --build="$BUILD"
    --prefix=/usr --sysconfdir=/etc/frr --localstatedir=/var
    --sbindir=/usr/lib/frr --libdir=/usr/lib/mipsel-linux-gnu
    --enable-user=root --enable-group=root
    --disable-capabilities --disable-doc --disable-watchfrr
    --disable-ospfapi --disable-ospfd --disable-ospf6d --disable-ripd
    --disable-ripngd --disable-isisd --disable-pimd --disable-pbrd
    --disable-nhrpd --disable-ldpd --disable-eigrpd --disable-babeld
    --disable-vrrpd --disable-bfdd --disable-pathd --disable-fabricd
    --disable-protobuf --with-crypto=internal
)

if [ "$MODE" = "blocker" ]; then
    BUILD_DIR="$WORK_DIR/frr-novtysh"
    safe_rm "$BUILD_DIR"
    mkdir -p "$BUILD_DIR"
    (
        cd "$BUILD_DIR"
        PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" \
        LDFLAGS="-L$PREFIX/lib" CPPFLAGS="-I$PREFIX/include" \
        "$SRC_COPY/configure" "${COMMON_ARGS[@]}" --disable-vtysh
    ) >"$LOG_DIR/frr-novtysh-configure.log" 2>&1 ||
        die "configure failed; see $LOG_DIR/frr-novtysh-configure.log"

    set +e
    ( cd "$BUILD_DIR" && make -j"$JOBS" ) >"$LOG_DIR/frr-novtysh-make.log" 2>&1
    rc=$?
    set -e
    if [ "$rc" -eq 0 ]; then
        die "expected --disable-vtysh to fail, but make succeeded"
    fi
    grep -q "VTYSH_READ.*undeclared" "$LOG_DIR/frr-novtysh-make.log" ||
        die "make failed without the expected VTYSH_READ error"
    printf 'reproduced --disable-vtysh failure; see %s\n' \
        "$LOG_DIR/frr-novtysh-make.log"
    exit 0
fi

case "$MODE" in
    vtysh)
        BUILD_DIR="$WORK_DIR/frr-vtysh"
        LOGPREFIX=frr-vtysh
        DESTDIR=${DESTDIR:-$WORK_DIR/frr-rootfs}
        MODE_ARGS=(--disable-mgmtd)
        ;;
    mgmtd)
        BUILD_DIR="$WORK_DIR/frr-mgmtd"
        LOGPREFIX=frr-mgmtd
        DESTDIR=${DESTDIR:-$WORK_DIR/frr-rootfs-mgmtd}
        MODE_ARGS=(--enable-mgmtd)
        ;;
    *)
        die "unknown EVPN_MIPS_BUILD_MODE: $MODE"
        ;;
esac

safe_rm "$BUILD_DIR"
safe_rm "$DESTDIR"
mkdir -p "$BUILD_DIR" "$DESTDIR"
(
    cd "$BUILD_DIR"
    PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" \
    LDFLAGS="-L$PREFIX/lib" CPPFLAGS="-I$PREFIX/include" \
    "$SRC_COPY/configure" "${COMMON_ARGS[@]}" "${MODE_ARGS[@]}" --enable-vtysh
) >"$LOG_DIR/$LOGPREFIX-configure.log" 2>&1 ||
    die "configure failed; see $LOG_DIR/$LOGPREFIX-configure.log"

( cd "$BUILD_DIR" && make -j"$JOBS" ) >"$LOG_DIR/$LOGPREFIX-make.log" 2>&1 ||
    die "make failed; see $LOG_DIR/$LOGPREFIX-make.log"
( cd "$BUILD_DIR" && make install DESTDIR="$DESTDIR" ) \
    >"$LOG_DIR/$LOGPREFIX-install.log" 2>&1 ||
    die "install failed; see $LOG_DIR/$LOGPREFIX-install.log"

ARTIFACTS=(
    "$DESTDIR/usr/lib/frr/bgpd"
    "$DESTDIR/usr/lib/frr/zebra"
    "$DESTDIR/usr/bin/vtysh"
    "$DESTDIR/usr/lib/mipsel-linux-gnu/libfrr.so.0.0.0"
)
if [ "$MODE" = "mgmtd" ]; then
    ARTIFACTS+=(
        "$DESTDIR/usr/lib/frr/mgmtd"
        "$DESTDIR/usr/lib/mipsel-linux-gnu/libmgmt_be_nb.so.0.0.0"
    )
fi
for f in "${ARTIFACTS[@]}"; do
    [ -f "$f" ] || die "expected artifact missing: $f"
done

max_glibc=$(
    for f in "${ARTIFACTS[@]}"; do
        mipsel-linux-gnu-readelf --version-info "$f"
    done | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1
) || true
max_glibc=${max_glibc#GLIBC_}
[ -n "$max_glibc" ] || die "could not determine required GLIBC version"
[ "$(printf '%s\n2.24\n' "$max_glibc" | sort -V | tail -1)" = "2.24" ] ||
    die "required GLIBC $max_glibc exceeds target 2.24"

printf 'FRR build complete: %s (max GLIBC %s)\n' "$DESTDIR" "$max_glibc"
