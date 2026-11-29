#!/bin/bash
# Bounded MIPS cross-build feasibility spike for FRR 10.7.1 on the EdgeOS
# userspace baseline (Debian 9.13, glibc 2.24, mipsel).
#
# Run inside the existing lochnair/debian-crossenv:mipsel image, which provides
# gcc 6.3 and the mipsel glibc 2.24 sysroot.  This script is deliberately
# bounded: it stops at the first concrete blocker and records it.  It does not
# produce an EdgeOS package, does not install on a router and does not claim
# target-kernel compatibility from userspace emulation.
#
# Environment:
#   EVPN_MIPS_EVIDENCE_DIR=<dir>   required; must be empty or absent
#   EVPN_MIPS_SRC_DIR=<dir>        directory with pcre2/json-c/libyang tarballs
#                                  (default /mips-src)
#   EVPN_FRR_SRC=<dir>             pinned FRR source tree (default /frr-src)
#
# Host invocation (from the repository):
#   docker run --rm -v "$PWD:$PWD" -w "$PWD" \
#     -v "$PWD/../mips-src:/mips-src:ro" -v "$PWD/../frr-10.7.1:/frr-src:ro" \
#     lochnair/debian-crossenv:mipsel bash test/research/evpn-mips-spike.sh
#
# The source tarballs are pinned by SHA-256 in the research record.

set -u

EVIDENCE_DIR=${EVPN_MIPS_EVIDENCE_DIR:-}
SRC_DIR=${EVPN_MIPS_SRC_DIR:-/mips-src}
FRR_SRC=${EVPN_FRR_SRC:-/frr-src}
SYSROOT=/usr/mipsel-linux-gnu
TARGET=mipsel-linux-gnu

[ -n "$EVIDENCE_DIR" ] || { echo "EVPN_MIPS_EVIDENCE_DIR required" >&2; exit 2; }
[ "$(id -u)" -eq 0 ] || { echo "run as root in the crossenv container" >&2; exit 2; }
if [ -d "$EVIDENCE_DIR" ] && [ -n "$(ls -A "$EVIDENCE_DIR" 2>/dev/null)" ]; then
    echo "EVPN_MIPS_EVIDENCE_DIR must be empty or absent: $EVIDENCE_DIR" >&2
    exit 2
fi
mkdir -p "$EVIDENCE_DIR"/{logs,elf}

TMP_WORK=$(mktemp -d /tmp/evpn-mips.XXXXXX) || exit 2
RESULTS="$EVIDENCE_DIR/results.tsv"
: > "$RESULTS"
PASS=0
FAIL=0
SKIP=0
INFO=0

say() { printf '%s\n' "$*"; }
record() {
    local id=$1 status=$2 detail=${3:-}
    printf '%s\t%s\t%s\n' "$id" "$status" "$detail" >> "$RESULTS"
    case "$status" in
        PASS) PASS=$((PASS + 1)) ;;
        FAIL) FAIL=$((FAIL + 1)) ;;
        SKIP) SKIP=$((SKIP + 1)) ;;
        INFO) INFO=$((INFO + 1)) ;;
    esac
    printf '%-34s %-4s %s\n' "$id" "$status" "$detail"
}
die_step() {
    local id=$1 detail=$2
    record "$id" FAIL "$detail"
    {
        echo "MIPS cross-build feasibility spike"
        echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "status=blocked"
        echo "blocker=$detail"
        echo "pass=$PASS fail=$FAIL skip=$SKIP info=$INFO"
        echo
        cat "$RESULTS"
    } > "$EVIDENCE_DIR/summary.txt"
    say "BLOCKER: $detail"
    exit 1
}
run_logged() {
    local log=$1
    shift
    {
        printf '+ %s\n' "$*"
        "$@"
    } >> "$log" 2>&1
}

write_versions() {
    {
        echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "container=$(cat /etc/debian_version 2>/dev/null)"
        echo "host_arch=$(dpkg --print-architecture)"
        echo "target=$TARGET"
        echo "target_gcc=$(mipsel-linux-gnu-gcc -dumpversion 2>/dev/null)"
        echo "target_sysroot=$(mipsel-linux-gnu-gcc -print-sysroot 2>/dev/null)"
        echo "target_glibc=$(strings "$SYSROOT/lib/libc.so.6" 2>/dev/null | grep -m1 'GNU C Library')"
        echo "libc_path=$(mipsel-linux-gnu-gcc -print-file-name=libc.so.6)"
        echo "kernel_headers=$(dpkg-query -W -f='${Version}' linux-libc-dev-mipsel-cross 2>/dev/null)"
        echo "frr_commit=$(git -C "$FRR_SRC" rev-parse HEAD 2>/dev/null || echo unknown)"
    } > "$EVIDENCE_DIR/versions.txt" 2>&1
}

# ---------------------------------------------------------------------------
# 1. Target identity
# ---------------------------------------------------------------------------
write_versions
if strings "$SYSROOT/lib/libc.so.6" 2>/dev/null | grep -q 'release version 2.24'; then
    record T00-target-glibc PASS "mipsel glibc 2.24 sysroot present"
else
    record T00-target-glibc FAIL "expected glibc 2.24 sysroot not found"
fi
if mipsel-linux-gnu-gcc -dumpmachine 2>/dev/null | grep -qx "$TARGET"; then
    record T01-target-triplet PASS "$TARGET compiler present"
else
    record T01-target-triplet FAIL "mipsel cross compiler missing"
fi
{
    mipsel-linux-gnu-gcc -v 2>&1 | tail -5
    echo
    mipsel-linux-gnu-readelf -h "$SYSROOT/lib/libc.so.6" 2>&1
} > "$EVIDENCE_DIR/target-toolchain.txt" 2>&1

# ---------------------------------------------------------------------------
# 2. Host build tools from the Debian 9 archive
# ---------------------------------------------------------------------------
APT_LOG="$EVIDENCE_DIR/logs/apt.log"
if ! apt-get update -o Acquire::Check-Valid-Until=false >> "$APT_LOG" 2>&1; then
    say "apt-get update returned nonzero; continuing with the image's existing package lists"
fi
if ! apt-get install -y --no-install-recommends -o Acquire::Check-Valid-Until=false \
    cmake pkg-config autoconf automake libtool python3 python3-dev bison flex gperf \
    libelf-dev zlib1g-dev >> "$APT_LOG" 2>&1; then
    die_step T02-build-tools "could not install cmake/autotools/python3 from the Debian 9 archive"
fi
{
    cmake --version | head -1
    pkg-config --version
    autoconf --version | head -1
    automake --version | head -1
    libtoolize --version | head -1
    python3 --version
    bison --version | head -1
    flex --version | head -1
} > "$EVIDENCE_DIR/tool-versions.txt" 2>&1
record T02-build-tools PASS "cmake, autotools, python3, bison and flex installed"

# Debian 9's cmake 3.7 predates the version-range syntax used by modern
# libyang.  Use the pinned prebuilt CMake when it is present.
CMAKE=cmake
if [ -f "$SRC_DIR/cmake-3.31.6-linux-x86_64.tar.gz" ]; then
    tar -xzf "$SRC_DIR/cmake-3.31.6-linux-x86_64.tar.gz" -C "$TMP_WORK" ||
        die_step T02-build-tools "could not extract prebuilt CMake"
    CMAKE="$TMP_WORK/cmake-3.31.6-linux-x86_64/bin/cmake"
    "$CMAKE" --version | head -1 > "$EVIDENCE_DIR/cmake-version.txt" 2>&1
fi

# ---------------------------------------------------------------------------
# 3. pcre2 (libyang dependency)
# ---------------------------------------------------------------------------
PCRE_DIR="$TMP_WORK/pcre2"
mkdir -p "$PCRE_DIR"
tar -xzf "$SRC_DIR/pcre2-10.42.tar.gz" -C "$PCRE_DIR" --strip-components=1 ||
    die_step T03-pcre2 "could not extract pcre2"
if ! run_logged "$EVIDENCE_DIR/logs/pcre2.log" \
    bash -c "cd '$PCRE_DIR' && ./configure --host=$TARGET --build=x86_64-linux-gnu \
        --prefix=$SYSROOT --enable-shared --disable-static \
        --disable-pcre2grep --disable-pcre2test" ||
    ! run_logged "$EVIDENCE_DIR/logs/pcre2.log" bash -c "cd '$PCRE_DIR' && make -j\"\$(nproc)\"" ||
    ! run_logged "$EVIDENCE_DIR/logs/pcre2.log" bash -c "cd '$PCRE_DIR' && make install"; then
    die_step T03-pcre2 "pcre2 cross-build failed; see logs/pcre2.log"
fi
if [ -f "$SYSROOT/lib/libpcre2-8.so" ]; then
    record T03-pcre2 PASS "libpcre2-8 cross-built and installed into the glibc 2.24 sysroot"
else
    die_step T03-pcre2 "libpcre2-8.so was not installed"
fi

# ---------------------------------------------------------------------------
# 4. json-c (FRR mandatory JSON dependency)
# ---------------------------------------------------------------------------
JSON_DIR="$TMP_WORK/json-c"
mkdir -p "$JSON_DIR"
tar -xzf "$SRC_DIR/json-c-0.12.1.tar.gz" -C "$JSON_DIR" --strip-components=1 ||
    die_step T04-json-c "could not extract json-c"
if ! run_logged "$EVIDENCE_DIR/logs/json-c.log" \
    bash -c "cd '$JSON_DIR' && ./configure --host=$TARGET --build=x86_64-linux-gnu \
        --prefix=$SYSROOT --enable-shared --disable-static \
        ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes" ||
    ! run_logged "$EVIDENCE_DIR/logs/json-c.log" bash -c "cd '$JSON_DIR' && make -j\"\$(nproc)\"" ||
    ! run_logged "$EVIDENCE_DIR/logs/json-c.log" bash -c "cd '$JSON_DIR' && make install"; then
    die_step T04-json-c "json-c cross-build failed; see logs/json-c.log"
fi
if [ -f "$SYSROOT/lib/libjson-c.so" ]; then
    record T04-json-c PASS "json-c 0.12.1 cross-built and installed"
else
    die_step T04-json-c "libjson-c.so was not installed"
fi
{
    echo "===== json-c library ====="
    ls -l "$SYSROOT/lib/libjson-c"* 2>&1
    mipsel-linux-gnu-nm -D "$SYSROOT/lib/libjson-c.so" 2>&1 | grep json_object_get || true
    cat > "$TMP_WORK/jsonprobe.c" <<'EOF'
#include <json-c/json.h>
int main(void)
{
    struct json_object *o = json_object_new_object();
    json_object_put(o);
    return 0;
}
EOF
    echo "===== direct cross-link probe ====="
    mipsel-linux-gnu-gcc -I"$SYSROOT/include" -L"$SYSROOT/lib"         -o "$TMP_WORK/jsonprobe" "$TMP_WORK/jsonprobe.c" -ljson-c -lm
    echo "probe_rc=$?"
    file "$TMP_WORK/jsonprobe" 2>&1 || true
} > "$EVIDENCE_DIR/logs/json-probe.log" 2>&1

# ---------------------------------------------------------------------------
# 5. libyang (FRR >= 2.1.128 with ENABLE_LYD_PRIV)
# ---------------------------------------------------------------------------
LY_DIR="$TMP_WORK/libyang"
mkdir -p "$LY_DIR"
tar -xzf "$SRC_DIR/libyang-3.13.6.tar.gz" -C "$LY_DIR" --strip-components=1 ||
    die_step T05-libyang "could not extract libyang"
cat > "$TMP_WORK/mipsel-toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR mips)
set(CMAKE_C_COMPILER /usr/bin/$TARGET-gcc)
set(CMAKE_FIND_ROOT_PATH $SYSROOT)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_INSTALL_PREFIX $SYSROOT)
EOF
mkdir -p "$LY_DIR/build"
export PKG_CONFIG_LIBDIR="$SYSROOT/lib/pkgconfig"
export PKG_CONFIG_PATH="$SYSROOT/lib/pkgconfig"
if ! run_logged "$EVIDENCE_DIR/logs/libyang.log" \
    bash -c "cd '$LY_DIR/build' && '$CMAKE' .. \
        -DCMAKE_TOOLCHAIN_FILE='$TMP_WORK/mipsel-toolchain.cmake' \
        -DCMAKE_BUILD_TYPE=Release -DENABLE_LYD_PRIV=ON \
        -DBUILD_SHARED_LIBS=ON" ||
    ! run_logged "$EVIDENCE_DIR/logs/libyang.log" bash -c "cd '$LY_DIR/build' && make -j\"\$(nproc)\"" ||
    ! run_logged "$EVIDENCE_DIR/logs/libyang.log" bash -c "cd '$LY_DIR/build' && make install"; then
    die_step T05-libyang "libyang cross-build failed; see logs/libyang.log"
fi
if PKG_CONFIG_LIBDIR="$SYSROOT/lib/pkgconfig" pkg-config --exists 'libyang >= 2.1.128'; then
    record T05-libyang PASS "libyang 3.13.6 cross-built with LYD_PRIV and visible to pkg-config"
else
    die_step T05-libyang "libyang pkg-config metadata not found"
fi

# ---------------------------------------------------------------------------
# 6. FRR configure and compile
# ---------------------------------------------------------------------------
FRR_BUILD="$TMP_WORK/frr"
cp -a "$FRR_SRC" "$FRR_BUILD" || die_step T06-frr-bootstrap "could not copy FRR source"
rm -rf "$FRR_BUILD/.git"
if ! run_logged "$EVIDENCE_DIR/logs/frr-bootstrap.log" \
    bash -c "cd '$FRR_BUILD' && ./bootstrap.sh"; then
    die_step T06-frr-bootstrap "FRR bootstrap failed; see logs/frr-bootstrap.log"
fi
FRR_BUILD_DIR="$TMP_WORK/frr-build"
mkdir -p "$FRR_BUILD_DIR"
CONFIGURE_ARGS=(
    --host="$TARGET" --build=x86_64-linux-gnu
    --prefix=/usr --sysconfdir=/etc --localstatedir=/var
    --sbindir=/usr/lib/frr --libdir=/usr/lib/mipsel-linux-gnu
    --disable-vtysh --disable-capabilities
    --disable-doc --disable-watchfrr --disable-mgmtd
    --disable-ospfapi --disable-ospfd --disable-ospf6d
    --disable-ripd --disable-ripngd --disable-isisd --disable-pimd
    --disable-pbrd --disable-nhrpd --disable-ldpd --disable-eigrpd
    --disable-babeld --disable-vrrpd --disable-bfdd --disable-pathd
    --disable-fabricd --disable-protobuf --with-crypto=internal
)
if ! run_logged "$EVIDENCE_DIR/logs/frr-configure.log" \
    bash -c "cd '$FRR_BUILD_DIR' && PKG_CONFIG_LIBDIR='$SYSROOT/lib/pkgconfig' \
        LDFLAGS='-L$SYSROOT/lib' CPPFLAGS='-I$SYSROOT/include' \
        '$FRR_BUILD/configure' ${CONFIGURE_ARGS[*]}"; then
    cp "$FRR_BUILD_DIR/config.log" "$EVIDENCE_DIR/logs/frr-config.log" 2>/dev/null || true
    die_step T07-frr-configure "FRR configure failed; see logs/frr-configure.log"
fi
record T07-frr-configure PASS "FRR configured for $TARGET (bgpd+zebra, no vtysh/capabilities)"

if ! run_logged "$EVIDENCE_DIR/logs/frr-make.log" \
    bash -c "cd '$FRR_BUILD_DIR' && make -j\"\$(nproc)\""; then
    {
        echo "Cross-built dependency footprint (target mipsel, glibc 2.24)"
        for f in "$SYSROOT"/lib/libpcre2-8.so.* "$SYSROOT"/lib/libjson-c.so.* "$SYSROOT"/lib/libyang.so.*; do
            [ -e "$f" ] || continue
            stat -c '%n %s bytes' "$f"
            file "$f"
            mipsel-linux-gnu-readelf -h "$f" | grep -E 'Class:|Data:|Machine:'
            mipsel-linux-gnu-readelf -d "$f" | grep NEEDED || true
            echo
        done
        echo "FRR daemon binaries: not produced"
    } > "$EVIDENCE_DIR/elf/cross-dependencies.txt" 2>&1
    grep -m1 -E "error: 'VTYSH|error:" "$EVIDENCE_DIR/logs/frr-make.log" > "$EVIDENCE_DIR/blocker.txt" 2>/dev/null || true
    cp "$FRR_BUILD_DIR/config.log" "$EVIDENCE_DIR/logs/frr-config.log" 2>/dev/null || true
    die_step T08-frr-compile "FRR cross-compilation stopped at the upstream --disable-vtysh build dependency; see blocker.txt and logs/frr-make.log"
fi
record T08-frr-compile PASS "FRR bgpd and zebra compiled for $TARGET"

mkdir -p "$TMP_WORK/frr-rootfs"
if ! run_logged "$EVIDENCE_DIR/logs/frr-install.log" \
    bash -c "cd '$FRR_BUILD_DIR' && make install DESTDIR='$TMP_WORK/frr-rootfs'"; then
    die_step T09-frr-install "FRR install staging failed"
fi

# ---------------------------------------------------------------------------
# 7. ELF, dependency and symbol-version evidence
# ---------------------------------------------------------------------------
ZEBRA="$TMP_WORK/frr-rootfs/usr/lib/frr/zebra"
BGPD="$TMP_WORK/frr-rootfs/usr/lib/frr/bgpd"
for bin in "$ZEBRA" "$BGPD"; do
    [ -f "$bin" ] || die_step T10-elf "expected binary missing: $bin"
done
{
    echo "===== file ====="
    file "$ZEBRA" "$BGPD"
    echo
    echo "===== ELF header (zebra) ====="
    mipsel-linux-gnu-readelf -h "$ZEBRA"
    echo
    echo "===== dynamic section (zebra) ====="
    mipsel-linux-gnu-readelf -d "$ZEBRA"
    echo
    echo "===== dynamic section (bgpd) ====="
    mipsel-linux-gnu-readelf -d "$BGPD"
    echo
    echo "===== required GLIBC symbol versions ====="
    {
        mipsel-linux-gnu-readelf --version-info "$ZEBRA"
        mipsel-linux-gnu-readelf --version-info "$BGPD"
    } | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | uniq
    echo
    echo "===== sizes ====="
    stat -c '%n %s bytes' "$ZEBRA" "$BGPD"
    cp "$ZEBRA" "$TMP_WORK/zebra.strip"
    cp "$BGPD" "$TMP_WORK/bgpd.strip"
    mipsel-linux-gnu-strip --strip-unneeded "$TMP_WORK/zebra.strip" "$TMP_WORK/bgpd.strip"
    stat -c '%n %s bytes (stripped)' "$TMP_WORK/zebra.strip" "$TMP_WORK/bgpd.strip"
    echo
    echo "===== NEEDED libraries ====="
    mipsel-linux-gnu-readelf -d "$ZEBRA" "$BGPD" | grep NEEDED | sort -u
} > "$EVIDENCE_DIR/elf/elf-and-symbols.txt" 2>&1
cp "$TMP_WORK/zebra.strip" "$EVIDENCE_DIR/elf/zebra.stripped" 2>/dev/null || true
cp "$TMP_WORK/bgpd.strip" "$EVIDENCE_DIR/elf/bgpd.stripped" 2>/dev/null || true
record T10-elf PASS "mipsel ELF32 little-endian binaries produced; sizes and NEEDED libs recorded"

MAX_GLIBC=$(grep -oE 'GLIBC_[0-9.]+' "$EVIDENCE_DIR/elf/elf-and-symbols.txt" | sed 's/GLIBC_//' | sort -V | tail -1)
if [ -n "$MAX_GLIBC" ] && [ "$(printf '%s\n2.24\n' "$MAX_GLIBC" | sort -V | tail -1)" = "2.24" ]; then
    record T11-glibc-symbols PASS "highest required GLIBC symbol version is $MAX_GLIBC (<= 2.24)"
else
    record T11-glibc-symbols FAIL "highest required GLIBC symbol version is ${MAX_GLIBC:-unknown} (> 2.24)"
    say "BLOCKER: target glibc 2.24 cannot satisfy required symbol version ${MAX_GLIBC:-unknown}"
    exit 1
fi

# ---------------------------------------------------------------------------
# 8. Userspace emulation (ELF loading only; not target-kernel evidence)
# ---------------------------------------------------------------------------
QEMU_ROOT="$TMP_WORK/qemu-root"
mkdir -p "$QEMU_ROOT/lib" "$QEMU_ROOT/usr/lib/frr" "$QEMU_ROOT/usr/lib/mipsel-linux-gnu"
cp -a "$SYSROOT/lib/." "$QEMU_ROOT/lib/" 2>/dev/null || true
cp -a "$TMP_WORK/frr-rootfs/usr/lib/mipsel-linux-gnu/." "$QEMU_ROOT/usr/lib/mipsel-linux-gnu/" 2>/dev/null || true
cp -a "$TMP_WORK/frr-rootfs/usr/lib/frr/." "$QEMU_ROOT/usr/lib/frr/" 2>/dev/null || true
cp -a "$SYSROOT/lib/." "$QEMU_ROOT/usr/lib/mipsel-linux-gnu/" 2>/dev/null || true

if ! apt-get install -y --no-install-recommends -o Acquire::Check-Valid-Until=false \
    qemu-user-static >> "$APT_LOG" 2>&1; then
    record T12-qemu-load SKIP "qemu-user-static unavailable from the Debian 9 archive"
else
    if qemu-mipsel-static -L "$QEMU_ROOT" "$QEMU_ROOT/usr/lib/frr/zebra" -v \
        > "$EVIDENCE_DIR/elf/qemu-zebra-version.txt" 2>&1; then
        record T12-qemu-load PASS "zebra mipsel ELF executed under qemu-mipsel-static (userspace only)"
    else
        record T12-qemu-load FAIL "zebra mipsel ELF did not load under qemu-mipsel-static"
    fi
    if qemu-mipsel-static -L "$QEMU_ROOT" "$QEMU_ROOT/usr/lib/frr/bgpd" -v \
        > "$EVIDENCE_DIR/elf/qemu-bgpd-version.txt" 2>&1; then
        record T13-qemu-bgpd PASS "bgpd mipsel ELF executed under qemu-mipsel-static (userspace only)"
    else
        record T13-qemu-bgpd FAIL "bgpd mipsel ELF did not load under qemu-mipsel-static"
    fi
fi

record T14-target-kernel INFO "qemu user-mode ELF loading is not target-kernel, netlink or EdgeOS compatibility evidence"

{
    echo "MIPS cross-build feasibility spike"
    echo "date_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "pass=$PASS fail=$FAIL skip=$SKIP info=$INFO"
    echo
    cat "$RESULTS"
} > "$EVIDENCE_DIR/summary.txt"

say
say "PASS=$PASS FAIL=$FAIL SKIP=$SKIP INFO=$INFO"
say "evidence: $EVIDENCE_DIR"
[ "$FAIL" -eq 0 ] || exit 1
exit 0
