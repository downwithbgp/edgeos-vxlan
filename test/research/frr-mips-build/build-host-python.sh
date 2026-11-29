#!/bin/bash
# Build host Python 3.8 for FRR 10.7.1's clippy/xref tooling.
#
# FRR's xref2vtysh.py uses Python 3.6+ f-strings.  Debian 9 (the target
# userspace baseline) ships Python 3.5, so the cross build needs a newer
# host-only Python.  This is build tooling; it is not part of the target
# deployment.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SRC_DIR=${EVPN_MIPS_SRC_DIR:-/mips-src}
WORK_DIR=${EVPN_MIPS_WORK_DIR:-/mips-build}
PREFIX=${EVPN_MIPS_PYTHON_PREFIX:-/opt/python3.8}
JOBS=${JOBS:-$(nproc)}
TARBALL=$SRC_DIR/Python-3.8.18.tgz

die() { printf 'build-host-python: %s\n' "$*" >&2; exit 2; }

safe_rm() {
    local d=$1
    case "$d" in
        ""|"/"|"/."|".") die "refusing to remove unsafe path: '$d'" ;;
    esac
    [ "${d#/}" != "$d" ] || die "refusing to remove non-absolute path: '$d'"
    rm -rf -- "$d"
}

[ -r "$TARBALL" ] || die "missing $TARBALL"
[ "$(id -u)" -eq 0 ] || die "run as root (the build installs into $PREFIX)"

for cmd in gcc make tar; do
    command -v "$cmd" >/dev/null 2>&1 || die "missing host tool: $cmd"
done

( cd "$SRC_DIR" && grep 'Python-3.8.18.tgz$' "$SCRIPT_DIR/sources.sha256" | sha256sum -c - )

safe_rm "$WORK_DIR/Python-3.8.18"
mkdir -p "$WORK_DIR" "$PREFIX"
tar -xzf "$TARBALL" -C "$WORK_DIR"

(
    cd "$WORK_DIR/Python-3.8.18"
    ./configure --prefix="$PREFIX" --enable-shared --with-ensurepip=no
    make -j"$JOBS"
    make install
)

LD_LIBRARY_PATH="$PREFIX/lib" "$PREFIX/bin/python3" -c \
    'import sys; assert sys.version_info[:2] == (3, 8); print(sys.version)'
printf 'host Python installed at %s\n' "$PREFIX"
