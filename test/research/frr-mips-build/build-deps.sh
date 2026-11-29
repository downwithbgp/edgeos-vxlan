#!/bin/bash
# Cross-build the mipsel dependency closure for FRR 10.7.1.
#
# Run inside lochnair/debian-crossenv:mipsel (Debian 9.13, GCC 6.3.0,
# glibc 2.24) as root.  Installs into the cross sysroot, which is an isolated
# container filesystem, not the host.
#
# Required inputs in EVPN_MIPS_SRC_DIR:
#   pcre2-10.42.tar.gz
#   json-c-0.12.1-github.tar.gz
#   libyang-3.13.6.tar.gz
#   cmake-3.31.6-linux-x86_64.tar.gz
#   ncurses-6.4.tar.gz
#   readline-8.2.tar.gz
#
# Usage:
#   EVPN_MIPS_SRC_DIR=/mips-src ./build-deps.sh
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SRC_DIR=${EVPN_MIPS_SRC_DIR:-/mips-src}
PREFIX=${EVPN_MIPS_PREFIX:-/usr/mipsel-linux-gnu}
WORK_DIR=${EVPN_MIPS_WORK_DIR:-/mips-build/deps}
LOG_DIR=${EVPN_MIPS_LOG_DIR:-/mips-build/logs}
TARGET=${EVPN_MIPS_TARGET:-mipsel-linux-gnu}
BUILD=x86_64-linux-gnu
JOBS=${JOBS:-$(nproc)}

die() { printf 'build-deps: %s\n' "$*" >&2; exit 2; }

safe_rm() {
    local d=$1
    case "$d" in
        ""|"/"|"/."|".") die "refusing to remove unsafe path: '$d'" ;;
    esac
    [ "${d#/}" != "$d" ] || die "refusing to remove non-absolute path: '$d'"
    rm -rf -- "$d"
}
log_step() { printf '===== %s =====\n' "$*"; }

[ "$(id -u)" -eq 0 ] || die "run as root in the crossenv container"
command -v "$TARGET-gcc" >/dev/null 2>&1 || die "missing $TARGET-gcc"
for cmd in tar make; do command -v "$cmd" >/dev/null 2>&1 || die "missing $cmd"; done
mkdir -p "$WORK_DIR" "$LOG_DIR"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"

check_hash() {
    local file=$1
    [ -r "$SRC_DIR/$file" ] || die "missing $SRC_DIR/$file"
    grep -q "  $file\$" "$SCRIPT_DIR/sources.sha256" ||
        die "no pinned hash for $file"
    ( cd "$SRC_DIR" && grep "  $file\$" "$SCRIPT_DIR/sources.sha256" |
        sha256sum -c - >/dev/null ) || die "hash mismatch: $file"
}

check_hash pcre2-10.42.tar.gz
check_hash json-c-0.12.1-github.tar.gz
check_hash libyang-3.13.6.tar.gz
check_hash cmake-3.31.6-linux-x86_64.tar.gz
check_hash ncurses-6.4.tar.gz
check_hash readline-8.2.tar.gz

log_step "pcre2 10.42"
PCRE="$WORK_DIR/pcre2"
safe_rm "$PCRE"; mkdir -p "$PCRE"
tar -xzf "$SRC_DIR/pcre2-10.42.tar.gz" -C "$PCRE" --strip-components=1
(
    cd "$PCRE"
    ./configure --host="$TARGET" --build="$BUILD" --prefix="$PREFIX" \
        --enable-shared --disable-static --disable-pcre2grep --disable-pcre2test
    make -j"$JOBS"
    make install
) >"$LOG_DIR/pcre2.log" 2>&1 || die "pcre2 build failed; see $LOG_DIR/pcre2.log"

log_step "json-c 0.12.1"
JSON="$WORK_DIR/json-c"
safe_rm "$JSON"; mkdir -p "$JSON"
tar -xzf "$SRC_DIR/json-c-0.12.1-github.tar.gz" -C "$JSON" --strip-components=1
(
    cd "$JSON"
    ./configure --host="$TARGET" --build="$BUILD" --prefix="$PREFIX" \
        --enable-shared --disable-static \
        ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes
    make -j"$JOBS"
    make install
) >"$LOG_DIR/json-c.log" 2>&1 || die "json-c build failed; see $LOG_DIR/json-c.log"

log_step "libyang 3.13.6"
if [ ! -x "$WORK_DIR/cmake-3.31.6-linux-x86_64/bin/cmake" ]; then
    tar -xzf "$SRC_DIR/cmake-3.31.6-linux-x86_64.tar.gz" -C "$WORK_DIR"
fi
CMAKE="$WORK_DIR/cmake-3.31.6-linux-x86_64/bin/cmake"
LY="$WORK_DIR/libyang"
safe_rm "$LY"; mkdir -p "$LY"
tar -xzf "$SRC_DIR/libyang-3.13.6.tar.gz" -C "$LY" --strip-components=1
cat >"$WORK_DIR/mipsel-toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR mips)
set(CMAKE_C_COMPILER /usr/bin/$TARGET-gcc)
set(CMAKE_FIND_ROOT_PATH $PREFIX)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_INSTALL_PREFIX $PREFIX)
EOF
mkdir -p "$LY/build"
(
    cd "$LY/build"
    "$CMAKE" .. -DCMAKE_TOOLCHAIN_FILE="$WORK_DIR/mipsel-toolchain.cmake" \
        -DCMAKE_BUILD_TYPE=Release -DENABLE_LYD_PRIV=ON -DBUILD_SHARED_LIBS=ON
    make -j"$JOBS"
    make install
) >"$LOG_DIR/libyang.log" 2>&1 || die "libyang build failed; see $LOG_DIR/libyang.log"

log_step "ncurses 6.4"
NC="$WORK_DIR/ncurses"
safe_rm "$NC"; mkdir -p "$NC"
tar -xzf "$SRC_DIR/ncurses-6.4.tar.gz" -C "$NC" --strip-components=1
(
    cd "$NC"
    ./configure --host="$TARGET" --build="$BUILD" --prefix="$PREFIX" \
        --with-shared --without-normal --without-debug --enable-widec \
        --without-manpages --without-tests --without-progs --with-termlib \
        --disable-stripping \
        --with-pkg-config-libdir="$PREFIX/lib/pkgconfig"
    make -j"$JOBS"
    # install.libs/install.includes avoids running the target tic on the host.
    make install.libs install.includes
) >"$LOG_DIR/ncurses.log" 2>&1 || die "ncurses build failed; see $LOG_DIR/ncurses.log"
ln -sf libtinfow.so "$PREFIX/lib/libtinfo.so"
ln -sf libncursesw.so "$PREFIX/lib/libncurses.so"

log_step "readline 8.2"
RL="$WORK_DIR/readline"
safe_rm "$RL"; mkdir -p "$RL"
tar -xzf "$SRC_DIR/readline-8.2.tar.gz" -C "$RL" --strip-components=1
(
    cd "$RL"
    ./configure --host="$TARGET" --build="$BUILD" --prefix="$PREFIX" \
        --with-curses --enable-shared --disable-static \
        LDFLAGS="-L$PREFIX/lib" CPPFLAGS="-I$PREFIX/include"
    make -j"$JOBS" SHLIB_LIBS="-lncursesw -ltinfow"
    make install
) >"$LOG_DIR/readline.log" 2>&1 || die "readline build failed; see $LOG_DIR/readline.log"

log_step "verification"
PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" pkg-config --exists 'libyang >= 2.1.128' ||
    die "libyang pkg-config metadata missing"
PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" pkg-config --exists libpcre2-8 ||
    die "pcre2 pkg-config metadata missing"
{
    for f in "$PREFIX"/lib/libpcre2-8.so.* "$PREFIX"/lib/libjson-c.so.* \
             "$PREFIX"/lib/libyang.so.* "$PREFIX"/lib/libncursesw.so.* \
             "$PREFIX"/lib/libtinfow.so.* "$PREFIX"/lib/libreadline.so.*; do
        [ -e "$f" ] || continue
        stat -c '%n %s bytes' "$f"
        file -L "$f"
        mipsel-linux-gnu-readelf -A "$f" |
            grep -E 'Tag_GNU_MIPS_ABI_FP|ISA:|FP ABI:'
        echo
    done
} >"$LOG_DIR/dependency-identities.txt" 2>&1

printf 'dependency closure installed under %s\n' "$PREFIX"
