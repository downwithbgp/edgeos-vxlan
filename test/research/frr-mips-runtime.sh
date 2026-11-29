#!/bin/bash
# Assemble and smoke-test a target-compatible mipsel FRR runtime closure.
#
# This script is for an isolated privileged Linux container or laboratory
# host.  It creates a named network namespace and chroots the MIPS binaries
# into the staged rootfs; it does not touch the caller's default network
# namespace or EdgeOS.
#
# Required environment:
#   EVPN_MIPS_TARGET_ROOT  retained EdgeOS 3.0.1 rootfs (read-only source)
#   EVPN_MIPS_INSTALL_ROOT FRR DESTDIR from build-frr.sh
#   EVPN_MIPS_DEPS_LIB_DIR directory containing libyang/json-c/pcre2/readline/
#                          ncurses libraries built by build-deps.sh
#   EVPN_MIPS_QEMU         qemu-mipsel-static (default /usr/bin/qemu-mipsel-static)
#
# Usage:
#   ./frr-mips-runtime.sh assemble   # build rootfs only
#   ./frr-mips-runtime.sh smoke      # assemble + start zebra/bgpd + vtysh check
#
# The full BGP/EVPN experiment configuration is documented in
# docs/research/frr-mips-feasibility.md; this harness deliberately stops at
# daemon initialization, ZAPI/VTY socket creation and vtysh inspection.
set -euo pipefail

ROOTFS=${EVPN_MIPS_ROOTFS:-/mips-runtime/rootfs}
INSTALL=${EVPN_MIPS_INSTALL_ROOT:-/mips-build/frr-rootfs}
TARGET_ROOT=${EVPN_MIPS_TARGET_ROOT:-}
DEPS_LIB_DIR=${EVPN_MIPS_DEPS_LIB_DIR:-/usr/mipsel-linux-gnu/lib}
QEMU=${EVPN_MIPS_QEMU:-/usr/bin/qemu-mipsel-static}
NS=${EVPN_MIPS_NS:-evpn-mips-smoke}
PREFIX=/usr/mipsel-linux-gnu

die() { printf 'frr-mips-runtime: %s\n' "$*" >&2; exit 2; }
say() { printf '%s\n' "$*"; }

safe_rm() {
    local d=$1
    case "$d" in
        ""|"/"|"/."|".") die "refusing to remove unsafe path: '$d'" ;;
    esac
    [ "${d#/}" != "$d" ] || die "refusing to remove non-absolute path: '$d'"
    rm -rf -- "$d"
}

usage() {
    sed -n '2,22p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0
}

[ "${1:-}" = "--help" ] && usage
case "${1:-assemble}" in
    assemble) MODE=assemble ;;
    smoke) MODE=smoke ;;
    *) die "unknown mode: ${1:-}" ;;
esac

[ "$(id -u)" -eq 0 ] || die "run as root (netns/chroot/mount are required)"
case "$ROOTFS" in
    /*) ;;
    *) die "EVPN_MIPS_ROOTFS must be an absolute path" ;;
esac
[ "$ROOTFS" != "/" ] || die "EVPN_MIPS_ROOTFS must not be /"
[ -n "$TARGET_ROOT" ] || die "EVPN_MIPS_TARGET_ROOT is required"
[ -d "$TARGET_ROOT/lib/mipsel-linux-gnu" ] || die "target rootfs has no mipsel libc"
[ -d "$INSTALL/usr/lib/frr" ] || die "missing FRR install: $INSTALL"
[ -x "$QEMU" ] || die "missing qemu-mipsel-static: $QEMU"
[ -d "$DEPS_LIB_DIR" ] || die "missing dependency library directory: $DEPS_LIB_DIR"

assemble() {
    say "assembling $ROOTFS"
    if mountpoint -q "$ROOTFS/proc" 2>/dev/null; then umount "$ROOTFS/proc" || true; fi
    if mountpoint -q "$ROOTFS/dev" 2>/dev/null; then umount "$ROOTFS/dev" || true; fi
    safe_rm "$ROOTFS"
    mkdir -p "$ROOTFS"/{lib/mipsel-linux-gnu,usr/lib/mipsel-linux-gnu,usr/bin,etc/frr,var/run/frr,var/log/frr,var/tmp/frr,tmp,dev,proc}
    cp -a "$TARGET_ROOT/lib/ld.so.1" "$ROOTFS/lib/"
    cp -a "$TARGET_ROOT/lib/mipsel-linux-gnu/." "$ROOTFS/lib/mipsel-linux-gnu/"
    if [ -e "$TARGET_ROOT/usr/lib/mipsel-linux-gnu/libatomic.so.1.2.0" ]; then
        cp -a "$TARGET_ROOT/usr/lib/mipsel-linux-gnu/libatomic.so.1.2.0" \
            "$ROOTFS/usr/lib/mipsel-linux-gnu/"
    fi
    for pattern in libpcre2-8.so* libjson-c.so* libyang.so* libreadline.so* \
                   libhistory.so* libncursesw.so* libtinfow.so*; do
        for f in "$DEPS_LIB_DIR"/$pattern; do
            [ -e "$f" ] || continue
            cp -a "$f" "$ROOTFS/usr/lib/mipsel-linux-gnu/"
        done
    done
    cp -a "$INSTALL/." "$ROOTFS/"
    cp -a "$QEMU" "$ROOTFS/usr/bin/qemu-mipsel-static"
    chmod 1777 "$ROOTFS/tmp"

    printf 'root:x:0:0:root:/root:/bin/sh\n' >"$ROOTFS/etc/passwd"
    printf 'root:x:0:\n' >"$ROOTFS/etc/group"
    printf 'passwd: files\ngroup: files\nhosts: files\n' >"$ROOTFS/etc/nsswitch.conf"
    printf '::1 localhost\n' >"$ROOTFS/etc/hosts"
    for f in services protocols; do
        [ -r "$TARGET_ROOT/etc/$f" ] && cp -a "$TARGET_ROOT/etc/$f" "$ROOTFS/etc/"
    done
    printf 'hostname mips-zebra\n!\n' >"$ROOTFS/etc/frr/zebra.conf"
    cat >"$ROOTFS/etc/frr/bgpd.conf" <<'EOF'
hostname mips-bgpd
!
router bgp 65001
 bgp router-id 10.0.0.1
 no bgp default ipv4-unicast
!
EOF
    printf 'service integrated-vtysh-config\n!\n' >"$ROOTFS/etc/frr/vtysh.conf"
}

CLEANUP_PIDS=()
cleanup() {
    for pid in "${CLEANUP_PIDS[@]:-}"; do
        kill -TERM "$pid" 2>/dev/null || true
    done
    if mountpoint -q "$ROOTFS/proc" 2>/dev/null; then umount "$ROOTFS/proc" || true; fi
    if mountpoint -q "$ROOTFS/dev" 2>/dev/null; then umount "$ROOTFS/dev" || true; fi
    ip netns del "$NS" 2>/dev/null || true
}

start_daemon() {
    local name=$1
    ip netns exec "$NS" chroot "$ROOTFS" /usr/bin/qemu-mipsel-static \
        "/usr/lib/frr/$name" -f "/etc/frr/$name.conf" \
        -z /var/run/frr/zserv.api -i "/var/run/frr/$name.pid" -P 0 \
        --log "file:/var/log/frr/$name.log" &
    CLEANUP_PIDS+=("$!")
}

run_vtysh() {
    ip netns exec "$NS" chroot "$ROOTFS" /usr/bin/qemu-mipsel-static \
        /usr/bin/vtysh "$@"
}

smoke() {
    trap cleanup EXIT
    ip netns add "$NS"
    ip netns exec "$NS" ip link set lo up
    mount --bind /proc "$ROOTFS/proc"
    mount --bind /dev "$ROOTFS/dev"
    export LD_LIBRARY_PATH="$PREFIX/lib"

    say "starting zebra"
    start_daemon zebra
    sleep 3
    say "starting bgpd"
    start_daemon bgpd
    sleep 3

    for sock in zserv.api zebra.vty bgpd.vty; do
        [ -S "$ROOTFS/var/run/frr/$sock" ] || die "missing socket: $sock"
    done
    run_vtysh -c 'show version' | head -1
    run_vtysh -c 'show interface brief'
    run_vtysh -d bgpd -c 'show memory' | sed -n '1,6p'
    say "smoke test passed"
}

assemble
if [ "$MODE" = "smoke" ]; then
    smoke
else
    say "rootfs assembled at $ROOTFS"
fi
