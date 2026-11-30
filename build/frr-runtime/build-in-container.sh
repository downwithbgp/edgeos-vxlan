#!/bin/bash
# shellcheck disable=SC1091,SC2086,SC2094
# In-container build for edgeos-frr-runtime.
#
# Runs as root inside the digest-pinned Debian 9.13 mipsel cross environment
# with no network access.  Every input is mounted read-only and verified
# before use.  The script builds the private dependency closure, FRR 10.7.1,
# the runtime payload and the Debian binary package.
set -euo pipefail

BUILD=${FRR_RUNTIME_BUILD_DIR:-/repo/build/frr-runtime}
SRC=${FRR_RUNTIME_SRC:-/src}
WORK=${FRR_RUNTIME_WORK:-/build}
OUT=${FRR_RUNTIME_OUT:-/out}
. "$BUILD/lib.sh"

LOG="$WORK/logs"
mkdir -p "$LOG" "$OUT/evidence"
exec > >(tee -a "$LOG/build.log") 2>&1

step()
{
    printf '\n===== %s =====\n' "$*"
}

run_logged() # run_logged NAME COMMAND...
{
    local name=$1
    shift
    "$@" 2>&1 | tee "$LOG/$name.log"
}

run_shell_logged() # run_shell_logged NAME SHELL-COMMAND
{
    local name=$1
    shift
    /bin/bash -c "$*" 2>&1 | tee "$LOG/$name.log"
}

fail()
{
    printf 'edgeos-frr-runtime build: %s\n' "$*" >&2
    exit 1
}

# ------------------------------------------------------------------ inputs
step "validate inputs"
frr_require_commands awk sha256sum tar gzip dpkg dpkg-query dpkg-deb \
    find sort sed file
frr_inputs_validate "$BUILD/inputs.conf"

PACKAGE_NAME=$(frr_input_get package-name)
PACKAGE_VERSION=$(frr_input_get package-version)
UPSTREAM_VERSION=$(frr_input_get upstream-version)
FRR_VERSION=$(frr_input_get frr-version)
FRR_COMMIT=$(frr_input_get frr-commit)
FRR_ARCHIVE=$(frr_input_get frr-archive)
FRR_ARCHIVE_SHA256=$(frr_input_get frr-archive-sha256)
PREFIX=$(frr_input_get runtime-prefix)
RUNTIME_VERSION=$(frr_input_get runtime-version)
TARGET_PROFILE=$(frr_input_get target-profile)
TARGET_GLIBC_MAX=$(frr_input_get target-glibc-max-required)
EPOCH=$(frr_input_get source-date-epoch)
DEB_COMPRESSION=$(frr_input_get deb-compression)

case "$PREFIX" in
    /usr/lib/edgeos-frr/*) ;;
    *) fail "runtime-prefix must be under /usr/lib/edgeos-frr: $PREFIX" ;;
esac
case "$EPOCH" in
    ''|*[!0-9]*) fail "invalid source-date-epoch: $EPOCH" ;;
esac
[ "${SOURCE_DATE_EPOCH:-}" = "$EPOCH" ] ||
    fail "SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH does not match inputs ($EPOCH)"

# Cross-check the source digest manifest with the input manifest.
for pair in \
    "frr-archive frr-archive-sha256" \
    "pcre2-archive pcre2-sha256" \
    "json-c-archive json-c-sha256" \
    "libyang-archive libyang-sha256" \
    "ncurses-archive ncurses-sha256" \
    "readline-archive readline-sha256" \
    "host-python-archive host-python-sha256" \
    "host-cmake-archive host-cmake-sha256"; do
    set -- $pair
    name=$(frr_input_get "$1")
    sha=$(frr_input_get "$2")
    grep -qxF "$sha  $name" "$BUILD/sources.sha256" ||
        fail "sources.sha256 does not pin $name at $sha"
done
frr_verify_sources "$BUILD/sources.sha256" "$SRC"

for p in 0001 0002; do
    patch_name=$(frr_input_get "patch-$p")
    patch_sha=$(frr_input_get "patch-$p-sha256")
    frr_verify_sha256 "$BUILD/$patch_name" "$patch_sha"
done

# --------------------------------------------------------------- build tools
step "install pinned build tools"
[ -d "$SRC/build-tools" ] || fail "missing $SRC/build-tools"
frr_verify_sources "$BUILD/build-tools.sha256" "$SRC/build-tools"
dpkg --unpack "$SRC"/build-tools/*.deb >/dev/null ||
    fail "cannot unpack the pinned build tools"
dpkg --configure -a >/dev/null ||
    fail "cannot configure the pinned build tools"
frr_require_commands m4 autoconf automake aclocal autoreconf libtoolize \
    bison flex pkg-config make patch perl \
    mipsel-linux-gnu-gcc mipsel-linux-gnu-ld mipsel-linux-gnu-readelf \
    mipsel-linux-gnu-strip

# --------------------------------------------------------------- toolchain
step "verify toolchain identity"
DEBIAN_VERSION=$(cat /etc/debian_version)
[ "$DEBIAN_VERSION" = "$(frr_input_get toolchain-os | sed 's/^debian-//')" ] ||
    fail "unexpected Debian version: $DEBIAN_VERSION"
GCC_VERSION=$(dpkg-query -W -f='${Version}' gcc-6-mipsel-linux-gnu 2>/dev/null || true)
[ "$GCC_VERSION" = "$(frr_input_get toolchain-gcc-version)" ] ||
    fail "unexpected mipsel GCC version: $GCC_VERSION"
BINUTILS_VERSION=$(dpkg-query -W -f='${Version}' binutils-mipsel-linux-gnu 2>/dev/null || true)
[ "$BINUTILS_VERSION" = "$(frr_input_get toolchain-binutils-version)" ] ||
    fail "unexpected mipsel binutils version: $BINUTILS_VERSION"
SYSROOT_GLIBC=$(dpkg-query -W -f='${Version}' libc6-mipsel-cross 2>/dev/null || true)
[ "$SYSROOT_GLIBC" = "$(frr_input_get toolchain-sysroot-glibc)" ] ||
    fail "unexpected cross sysroot glibc: $SYSROOT_GLIBC"
for check in \
    "autoconf:buildsystem-autoconf" \
    "automake:buildsystem-automake" \
    "libtool:buildsystem-libtool" \
    "make:buildsystem-make" \
    "patch:buildsystem-patch" \
    "bison:buildsystem-bison" \
    "flex:buildsystem-flex" \
    "pkg-config:buildsystem-pkg-config" \
    "m4:buildsystem-m4" \
    "autotools-dev:buildsystem-autotools-dev" \
    "libltdl7:buildsystem-libltdl7" \
    "libglib2.0-0:buildsystem-libglib2" \
    "libsigsegv2:buildsystem-libsigsegv2" \
    "libbison-dev:buildsystem-libbison-dev" \
    "libelf-dev:buildsystem-libelf-dev" \
    "libelf1:buildsystem-libelf1" \
    "dpkg:buildsystem-dpkg"; do
    tool=${check%%:*}
    key=${check#*:}
    actual=$(dpkg-query -W -f='${Version}' "$tool" 2>/dev/null || true)
    [ "$actual" = "$(frr_input_get "$key")" ] ||
        fail "unexpected $tool version: $actual"
done
mipsel-linux-gnu-gcc --version | head -1 | grep -q '6\.3\.0' ||
    fail "mipsel-linux-gnu-gcc is not GCC 6.3.0"
mipsel-linux-gnu-ld --version | head -1 | grep -q '2\.28' ||
    fail "mipsel-linux-gnu-ld is not binutils 2.28"

umask 0022
export LC_ALL=C LANG=C TZ=UTC SOURCE_DATE_EPOCH="$EPOCH"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
JOBS=${JOBS:-$(nproc)}

# ------------------------------------------------------------------ python
step "build host Python $(frr_input_get host-python-version)"
PY_PREFIX="$WORK/python3.8"
if [ ! -x "$PY_PREFIX/bin/python3" ]; then
    frr_safe_rm "$WORK/Python-3.8.18"
    tar -xzf "$SRC/$(frr_input_get host-python-archive)" -C "$WORK" --no-same-owner
    cat >"$WORK/Python-3.8.18/Modules/Setup.local" <<'PYEOF'
*disabled*
_ctypes
_ssl
zlib
_bz2
_lzma
_sqlite3
readline
_curses
_curses_panel
dbm
gdbm
nis
ossaudiodev
spwd
syslog
tkinter
uuid
PYEOF
    run_shell_logged host-python-configure "
        cd '$WORK/Python-3.8.18' &&
        ./configure --prefix='$PY_PREFIX' --enable-shared --with-ensurepip=no"
    run_shell_logged host-python-make "cd '$WORK/Python-3.8.18' && make -j'$JOBS'"
    run_shell_logged host-python-install "cd '$WORK/Python-3.8.18' && make install"
fi
PYTHON="$PY_PREFIX/bin/python3"
[ -x "$PYTHON" ] || fail "host Python was not installed"
LD_LIBRARY_PATH="$PY_PREFIX/lib" "$PYTHON" -c \
    'import sys; assert sys.version_info[:2] == (3, 8), sys.version' ||
    fail "host Python is not 3.8"
export LD_LIBRARY_PATH="$PY_PREFIX/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export PATH="$PY_PREFIX/bin:$PATH"
export PYTHON

# --------------------------------------------------------------- dependents
step "build private dependency closure"
frr_safe_rm "$PREFIX"
mkdir -p "$PREFIX/lib" "$PREFIX/lib/pkgconfig" "$PREFIX/include"
DEPS="$WORK/deps"
mkdir -p "$DEPS"

extract_dep()
{
    local archive=$1 dir=$2
    frr_safe_rm "$dir"
    mkdir -p "$dir"
    tar -xzf "$SRC/$archive" -C "$dir" --strip-components=1 --no-same-owner
}

step "pcre2 $(frr_input_get pcre2-version)"
extract_dep "$(frr_input_get pcre2-archive)" "$DEPS/pcre2"
run_shell_logged pcre2-configure "
    cd '$DEPS/pcre2' &&
    ./configure --host=mipsel-linux-gnu --build=x86_64-linux-gnu \
        --prefix='$PREFIX' --libdir='$PREFIX/lib' \
        --enable-shared --disable-static \
        --disable-pcre2grep --disable-pcre2test"
run_shell_logged pcre2-make "cd '$DEPS/pcre2' && make -j'$JOBS'"
run_shell_logged pcre2-install "cd '$DEPS/pcre2' && make install"

step "json-c $(frr_input_get json-c-version)"
extract_dep "$(frr_input_get json-c-archive)" "$DEPS/json-c"
run_shell_logged json-c-configure "
    cd '$DEPS/json-c' &&
    ./configure --host=mipsel-linux-gnu --build=x86_64-linux-gnu \
        --prefix='$PREFIX' --libdir='$PREFIX/lib' \
        --enable-shared --disable-static \
        ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes"
run_shell_logged json-c-make "cd '$DEPS/json-c' && make -j'$JOBS'"
run_shell_logged json-c-install "cd '$DEPS/json-c' && make install"

step "libyang $(frr_input_get libyang-version)"
if [ ! -x "$WORK/cmake/bin/cmake" ]; then
    tar -xzf "$SRC/$(frr_input_get host-cmake-archive)" -C "$WORK" --no-same-owner
    CMakeDir=$(find "$WORK" -maxdepth 1 -mindepth 1 -type d -name 'cmake-*' | head -1)
    [ -n "$CMakeDir" ] || fail "cmake archive did not contain a directory"
    mv "$CMakeDir" "$WORK/cmake"
fi
CMAKE="$WORK/cmake/bin/cmake"
extract_dep "$(frr_input_get libyang-archive)" "$DEPS/libyang"
cat >"$WORK/mipsel-toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR mips)
set(CMAKE_C_COMPILER /usr/bin/mipsel-linux-gnu-gcc)
set(CMAKE_C_FLAGS "-O2 -g -fdebug-prefix-map=$WORK=/build")
set(CMAKE_FIND_ROOT_PATH $PREFIX)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
set(CMAKE_INSTALL_PREFIX $PREFIX)
set(CMAKE_INSTALL_LIBDIR lib)
set(CMAKE_INSTALL_RPATH $PREFIX/lib)
set(CMAKE_BUILD_WITH_INSTALL_RPATH OFF)
EOF
mkdir -p "$DEPS/libyang/build"
run_shell_logged libyang-configure "
    cd '$DEPS/libyang/build' &&
    '$CMAKE' .. -DCMAKE_TOOLCHAIN_FILE='$WORK/mipsel-toolchain.cmake' \
        -DCMAKE_BUILD_TYPE=Release -DENABLE_LYD_PRIV=ON -DBUILD_SHARED_LIBS=ON"
run_shell_logged libyang-make "cd '$DEPS/libyang/build' && make -j'$JOBS'"
run_shell_logged libyang-install "cd '$DEPS/libyang/build' && make install"

step "ncurses $(frr_input_get ncurses-version)"
extract_dep "$(frr_input_get ncurses-archive)" "$DEPS/ncurses"
run_shell_logged ncurses-configure "
    cd '$DEPS/ncurses' &&
    ./configure --host=mipsel-linux-gnu --build=x86_64-linux-gnu \
        --prefix='$PREFIX' --libdir='$PREFIX/lib' \
        --with-shared --without-normal --without-debug --enable-widec \
        --without-manpages --without-tests --without-progs --with-termlib \
        --disable-stripping \
        --with-pkg-config-libdir='$PREFIX/lib/pkgconfig'"
run_shell_logged ncurses-make "cd '$DEPS/ncurses' && make -j'$JOBS'"
run_shell_logged ncurses-install \
    "cd '$DEPS/ncurses' && make install.libs install.includes"
ln -sf libtinfow.so "$PREFIX/lib/libtinfo.so"
ln -sf libncursesw.so "$PREFIX/lib/libncurses.so"

step "readline $(frr_input_get readline-version)"
extract_dep "$(frr_input_get readline-archive)" "$DEPS/readline"
run_shell_logged readline-configure "
    cd '$DEPS/readline' &&
    ./configure --host=mipsel-linux-gnu --build=x86_64-linux-gnu \
        --prefix='$PREFIX' --libdir='$PREFIX/lib' \
        --with-curses --enable-shared --disable-static \
        LDFLAGS='-L$PREFIX/lib -Wl,-rpath,$PREFIX/lib' \
        CPPFLAGS='-I$PREFIX/include'"
run_shell_logged readline-make \
    "cd '$DEPS/readline' && make -j'$JOBS' SHLIB_LIBS='-lncursesw -ltinfow'"
run_shell_logged readline-install "cd '$DEPS/readline' && make install"

PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" pkg-config --exists 'libyang >= 2.1.128' ||
    fail "libyang pkg-config metadata is missing"
PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" pkg-config --exists libpcre2-8 ||
    fail "pcre2 pkg-config metadata is missing"

# --------------------------------------------------------------------- FRR
step "extract and patch FRR $FRR_VERSION"
FRR_SRC="$WORK/frr-src"
frr_safe_rm "$FRR_SRC"
mkdir -p "$FRR_SRC"
tar -xzf "$SRC/$FRR_ARCHIVE" -C "$FRR_SRC" --strip-components=1 --no-same-owner
grep -q "AC_INIT(\[frr\], \[$FRR_VERSION\]" "$FRR_SRC/configure.ac" ||
    fail "FRR archive is not version $FRR_VERSION"
for p in "$BUILD"/patches/*.patch; do
    step "apply $(basename "$p")"
    run_logged "patch-$(basename "$p")" \
        patch -p1 --fuzz=0 --no-backup-if-mismatch -d "$FRR_SRC" <"$p"
done
grep -q 'memcpy(STREAM_DATA(s) + s->endp, &hdr, sizeof(hdr));' \
    "$FRR_SRC/lib/mgmt_msg.c" ||
    fail "alignment correction is not present in the patched source"
[ -f "$FRR_SRC/tests/lib/test_mgmt_msg.c" ] ||
    fail "alignment regression test is not present in the patched source"

step "bootstrap FRR"
run_shell_logged frr-bootstrap "cd '$FRR_SRC' && ./bootstrap.sh"

FRR_BUILD="$WORK/frr-build"
frr_safe_rm "$FRR_BUILD"
mkdir -p "$FRR_BUILD"
CFLAGS="-O2 -g -fdebug-prefix-map=$WORK=/build"
CPPFLAGS="-I$PREFIX/include"
LDFLAGS="-L$PREFIX/lib -Wl,--build-id=sha1"

step "configure FRR"
run_shell_logged frr-configure "
    cd '$FRR_BUILD' &&
    PKG_CONFIG_LIBDIR='$PREFIX/lib/pkgconfig' \
    PKG_CONFIG_PATH='$PREFIX/lib/pkgconfig' \
    CFLAGS='$CFLAGS' CPPFLAGS='$CPPFLAGS' LDFLAGS='$LDFLAGS' \
    '$FRR_SRC/configure' \
        --host=mipsel-linux-gnu --build=x86_64-linux-gnu \
        --prefix=/usr --exec-prefix='$PREFIX' \
        --bindir='$PREFIX/bin' --sbindir='$PREFIX/bin' \
        --libdir='$PREFIX/lib' --libexecdir='$PREFIX/libexec' \
        --datarootdir='$PREFIX/share' --sysconfdir='$PREFIX/etc' \
        --localstatedir=/run/edgeos-frr --runstatedir=/run/edgeos-frr \
        --with-yangmodelsdir='$PREFIX/share/yang' \
        --with-moduledir='$PREFIX/lib/frr/modules' \
        --enable-vtysh --enable-mgmtd \
        --enable-user=root --enable-group=root --disable-capabilities \
        --disable-watchfrr --disable-doc --disable-static \
        --disable-snmp --disable-zeromq --disable-rpki --disable-bgp-bmp \
        --disable-grpc --disable-sysrepo --disable-fpm --disable-scripting \
        --disable-pam --disable-pcreposix --disable-protobuf \
        --with-crypto=internal \
        --disable-ospfapi --disable-ospfclient --disable-ospfd \
        --disable-ospf6d --disable-ripd --disable-ripngd --disable-isisd \
        --disable-pimd --disable-pim6d --disable-pbrd --disable-nhrpd \
        --disable-ldpd --disable-eigrpd --disable-babeld --disable-vrrpd \
        --disable-bfdd --disable-pathd --disable-fabricd --disable-sharpd"

step "make FRR"
run_shell_logged frr-make "cd '$FRR_BUILD' && make -j'$JOBS'"
step "build alignment regression test"
run_shell_logged frr-test-mgmt-msg \
    "cd '$FRR_BUILD' && make -j'$JOBS' tests/lib/test_mgmt_msg"
[ -x "$FRR_BUILD/tests/lib/test_mgmt_msg" ] ||
    fail "alignment regression test binary was not built"

STAGE="$WORK/stage"
frr_safe_rm "$STAGE"
mkdir -p "$STAGE"
step "install FRR into the staging root"
run_shell_logged frr-install \
    "cd '$FRR_BUILD' && make install DESTDIR='$STAGE'"

# ------------------------------------------------------------------ staging
step "assemble the private runtime payload"
STAGE_PREFIX="$STAGE$PREFIX"
[ -d "$STAGE_PREFIX" ] || fail "FRR install did not create $PREFIX"

# Keep exactly the selected daemons and client executables.
mkdir -p "$STAGE_PREFIX/bin"
find "$STAGE_PREFIX/bin" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) \
    ! -name mgmtd ! -name zebra ! -name bgpd ! -name staticd ! -name vtysh \
    -delete
for exe in mgmtd zebra bgpd staticd vtysh; do
    [ -x "$STAGE_PREFIX/bin/$exe" ] || fail "missing packaged executable: $exe"
done

# FRR libraries: keep the runtime SONAMEs only.
find "$STAGE_PREFIX/lib" -mindepth 1 -maxdepth 1 \
    \( -type f -o -type l \) \
    ! -name 'libfrr.so*' ! -name 'libmgmt_be_nb.so*' -delete
find "$STAGE_PREFIX/lib" -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} +
rm -f "$STAGE_PREFIX/lib/libfrr.so" "$STAGE_PREFIX/lib/libmgmt_be_nb.so"
for lib in libfrr.so.0.0.0 libfrr.so.0; do
    [ -e "$STAGE_PREFIX/lib/$lib" ] || fail "missing FRR library: $lib"
done

# Private dependency closure.  Copy real files and SONAME symlinks only.
copy_private_lib()
{
    local pattern=$1 f
    for f in "$PREFIX"/lib/$pattern; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        cp -a "$f" "$STAGE_PREFIX/lib/"
    done
}
for pattern in 'libyang.so.3*' 'libjson-c.so.2*' 'libpcre2-8.so.0*' \
               'libreadline.so.8*' 'libncursesw.so.6*' 'libtinfow.so.6*'; do
    copy_private_lib "$pattern"
done

# Runtime YANG modules only.
find "$STAGE_PREFIX/share/yang" -mindepth 1 -maxdepth 1 -type f \
    ! -name '*.yang' -delete 2>/dev/null || true
mkdir -p "$STAGE_PREFIX/share/yang"
[ "$(find "$STAGE_PREFIX/share/yang" -maxdepth 1 -name '*.yang' | wc -l)" -gt 20 ] ||
    fail "FRR YANG module set is incomplete"

# Configuration and runtime directories are package-owned and empty.
case "$STAGE_PREFIX" in */usr/lib/edgeos-frr/*) ;; *) fail "unsafe stage prefix: $STAGE_PREFIX" ;; esac
rm -rf "${STAGE_PREFIX:?}/etc" "$STAGE_PREFIX/share/man" "$STAGE_PREFIX/share/doc" \
    "$STAGE_PREFIX/share/info" "$STAGE_PREFIX/include" "$STAGE_PREFIX/libexec" \
    "$STAGE_PREFIX/lib/pkgconfig" "$STAGE_PREFIX/lib/frr" \
    "$STAGE_PREFIX/share/frr" "$STAGE_PREFIX/share/snmp" \
    "$STAGE_PREFIX/share/bash-completion" "$STAGE_PREFIX/share/vtysh"
rm -rf "$STAGE/usr/include" "$STAGE/usr/sbin" "$STAGE/usr/share/man" "$STAGE/usr/share/frr" "$STAGE/usr/share/doc/frr" "$STAGE/usr/lib/frr" "$STAGE/usr/lib/systemd/system/frr.service" "$STAGE/usr/lib/tmpfiles.d/frr.conf"
mkdir -p "$STAGE_PREFIX/etc/frr" "$STAGE_PREFIX/share/licenses"
find "$STAGE_PREFIX/lib" -maxdepth 1 -type f \( -name '*.la' -o -name '*.a' \) -delete
find "$STAGE_PREFIX" -type d -empty -not -path "$STAGE_PREFIX/etc/frr" -delete 2>/dev/null || true
mkdir -p "$STAGE_PREFIX/etc/frr"
mkdir -p "$STAGE_PREFIX/share/licenses"

# Lifecycle helper (consumer contract).
install -m 0755 "$BUILD/tools/edgeos-frr-runtime-hold.sh" \
    "$STAGE_PREFIX/bin/edgeos-frr-runtime-hold"

# Licenses and package documentation.
license_src()
{
    local dest=$1
    shift
    local f
    for f in "$@"; do
        if [ -f "$f" ]; then
            cp "$f" "$STAGE_PREFIX/share/licenses/$dest"
            return 0
        fi
    done
    fail "license text not found for $dest (looked for: $*)"
}
mkdir -p "$STAGE_PREFIX/share/licenses/frr"
cp -a "$FRR_SRC/doc/licenses/." "$STAGE_PREFIX/share/licenses/frr/"
license_src frr-COPYING "$FRR_SRC/COPYING"
license_src libyang-LICENSE "$DEPS/libyang/LICENSE" "$DEPS/libyang/LICENSE.md"
license_src json-c-COPYING "$DEPS/json-c/COPYING"
license_src pcre2-LICENCE "$DEPS/pcre2/LICENCE" "$DEPS/pcre2/LICENSE"
license_src ncurses-COPYING "$DEPS/ncurses/COPYING"
license_src readline-COPYING "$DEPS/readline/COPYING"
install -m 0644 "$BUILD/debian/copyright" "$STAGE_PREFIX/share/licenses/edgeos-frr-runtime-copyright"

# Build inputs and manifest inputs are package-owned data.
install -m 0644 "$BUILD/inputs.conf" "$STAGE_PREFIX/share/build-inputs.conf"
install -m 0644 "$BUILD/sources.sha256" "$STAGE_PREFIX/share/build-sources.sha256"

# Document the composite license inventory.
cat >"$STAGE_PREFIX/share/licenses/LICENSE-INVENTORY.txt" <<EOF
edgeos-frr-runtime composite license inventory
===============================================

FRRouting $FRR_VERSION (commit $FRR_COMMIT)
  License: GPL-2.0-or-later (composite; individual files vary)
  Source:  frr-10.7.1-github.tar.gz
  SHA-256: $FRR_ARCHIVE_SHA256
  Local patches: 0001 (mgmt_msg alignment), 0002 (regression test)

libyang $(frr_input_get libyang-version)
  License: BSD-3-Clause
  Source:  $(frr_input_get libyang-archive)
  SHA-256: $(frr_input_get libyang-sha256)

json-c $(frr_input_get json-c-version)
  License: MIT
  Source:  $(frr_input_get json-c-archive)
  SHA-256: $(frr_input_get json-c-sha256)

pcre2 $(frr_input_get pcre2-version)
  License: BSD-3-Clause
  Source:  $(frr_input_get pcre2-archive)
  SHA-256: $(frr_input_get pcre2-sha256)

ncurses $(frr_input_get ncurses-version)
  License: MIT-style (ncurses license)
  Source:  $(frr_input_get ncurses-archive)
  SHA-256: $(frr_input_get ncurses-sha256)

readline $(frr_input_get readline-version)
  License: GPL-3.0-or-later
  Source:  $(frr_input_get readline-archive)
  SHA-256: $(frr_input_get readline-sha256)

Target-provided libraries (not redistributed)
  libc6, libm, libpthread, librt, libdl, libcrypt (LGPL-2.1-or-later)
  libatomic1, libgcc1 (GCC Runtime Library Exception)
EOF

# Strip target binaries and libraries with the target strip.
find "$STAGE_PREFIX/bin" -type f ! -name edgeos-frr-runtime-hold -exec \
    mipsel-linux-gnu-strip --strip-unneeded {} +
find "$STAGE_PREFIX/lib" -type f -name '*.so.*' -exec \
    mipsel-linux-gnu-strip --strip-unneeded {} +

# Normalise modes and timestamps before computing the payload manifest.
chmod 0755 "$STAGE_PREFIX/bin"/* "$STAGE_PREFIX" \
    "$STAGE_PREFIX/lib" "$STAGE_PREFIX/share" "$STAGE_PREFIX/share/yang" \
    "$STAGE_PREFIX/share/licenses" "$STAGE_PREFIX/etc" "$STAGE_PREFIX/etc/frr"
chmod 0644 "$STAGE_PREFIX/lib"/* "$STAGE_PREFIX/share/yang"/* \
    "$STAGE_PREFIX/share/licenses"/* "$STAGE_PREFIX/share"/*.conf \
    "$STAGE_PREFIX/share/build-sources.sha256" 2>/dev/null || true
find "$STAGE_PREFIX" -type d -exec chmod 0755 {} +
find "$STAGE_PREFIX" -type f -exec chmod go-w {} +
find "$STAGE_PREFIX" -type f -perm /111 -exec chmod 0755 {} +
find "$STAGE" \( -type f -o -type l \) -exec touch -h -d "@$EPOCH" {} +
find "$STAGE" -type d -exec touch -h -d "@$EPOCH" {} +
ln -sfn "$RUNTIME_VERSION" "$STAGE/usr/lib/edgeos-frr/current"

# --------------------------------------------------------------- manifests
step "generate runtime and payload manifests"

payload_manifest_rel="share/payload.manifest"
payload_manifest="$STAGE_PREFIX/$payload_manifest_rel"
: >"$payload_manifest"
(
    cd "$STAGE_PREFIX"
    find . -mindepth 1 ! -path './share/payload.manifest' \
        ! -path './share/package-files.manifest' \
        ! -path './share/edgeos-frr-runtime.manifest' \
        -printf '%y %m %p\n' | LC_ALL=C sort -k3 |
    while read -r type mode path; do
        case "$type" in
            f)
                sha=$(sha256sum -- "$path" | awk '{print $1}')
                printf '%s %s %s\n' "$sha" "$mode" "${path#./}"
                ;;
            l)
                printf 'symlink - %s -> %s\n' "${path#./}" "$(readlink "$path")"
                ;;
            d)
                printf 'dir - %s\n' "${path#./}"
                ;;
        esac
    done
) >"$payload_manifest"
PAYLOAD_SHA=$(frr_sha256_file "$payload_manifest")
BUILD_INPUTS_SHA=$(frr_sha256_file "$STAGE_PREFIX/share/build-inputs.conf")
BUILD_IDENTITY=$(printf '%s\n%s\n' "$BUILD_INPUTS_SHA" "$PAYLOAD_SHA" |
    sha256sum | awk '{print $1}')

cat >"$STAGE_PREFIX/share/edgeos-frr-runtime.manifest" <<EOF
runtime-format=1
runtime-name=$PACKAGE_NAME
package-version=$PACKAGE_VERSION
upstream-version=$UPSTREAM_VERSION
frr-version=$FRR_VERSION
frr-commit=$FRR_COMMIT
patch-0001=$(frr_input_get patch-0001)
patch-0001-sha256=$(frr_input_get patch-0001-sha256)
patch-0002=$(frr_input_get patch-0002)
patch-0002-sha256=$(frr_input_get patch-0002-sha256)
build-identity=sha256:$BUILD_IDENTITY
architecture=mipsel
elf-class=ELF32
elf-endian=little
isa=mips32r2
abi=o32
float-abi=fpxx
interpreter=/lib/ld.so.1
glibc-max-required=$TARGET_GLIBC_MAX
target-profile=$TARGET_PROFILE
runtime-prefix=$PREFIX
current-prefix=/usr/lib/edgeos-frr/current
bin-dir=$PREFIX/bin
lib-dir=$PREFIX/lib
yang-dir=$PREFIX/share/yang
config-dir=$PREFIX/etc/frr
run-dir=/run/edgeos-frr
pathspace-run-dir=/run/edgeos-frr/frr
pathspace-libstate-dir=/run/edgeos-frr/lib/frr
daemons=mgmtd,zebra,bgpd,staticd
management-executables=vtysh,mgmtd
daemon-executables=mgmtd,zebra,bgpd,staticd
client-executables=vtysh
lifecycle-helper=$PREFIX/bin/edgeos-frr-runtime-hold
run-as=root
capabilities=none
service-units=none
auto-start=none
supported-mode=coherent-mgmtd
no-mgmtd-fallback=forbidden
payload-manifest=$payload_manifest_rel
payload-manifest-sha256=$PAYLOAD_SHA
package-files-manifest=share/package-files.manifest
qualified-capabilities=mgmtd-frontend,zebra-zapi,zebra-backend-registration,bgp-l2vpn-evpn-session,evpn-type-2-mac-ip,evpn-type-3,vtysh-management,alignment-regression
unqualified-capabilities=bgp-ipv6-unicast-route-exchange,zebra-evpn-fdb-package-level,evpn-type-2-mac-only,l3vni,irb,type-5,multihoming,single-vxlan-device,hardware-offload,ipv4-evpn,mac-mobility-sequence,dedicated-user,file-capabilities,no-mgmtd-execution
EOF

# ------------------------------------------------------------------- docs
step "install package documentation"
DOCDIR="$STAGE/usr/share/doc/$PACKAGE_NAME"
mkdir -p "$DOCDIR"
install -m 0644 "$BUILD/debian/copyright" "$DOCDIR/copyright"
install -m 0644 "$BUILD/debian/README.Debian" "$DOCDIR/README.Debian"
gzip -9n -c "$BUILD/debian/changelog" >"$DOCDIR/changelog.Debian.gz"
chmod 0644 "$DOCDIR/changelog.Debian.gz"
install -m 0644 "$STAGE_PREFIX/share/licenses/LICENSE-INVENTORY.txt" \
    "$DOCDIR/LICENSE-INVENTORY.txt"
ln -sfn "../../../lib/edgeos-frr/$RUNTIME_VERSION/share/licenses" "$DOCDIR/licenses"
find "$STAGE" -type d -exec chmod 0755 {} +
find "$STAGE" -type f -exec chmod go-w {} +
find "$STAGE" -type f -perm /111 -exec chmod 0755 {} +
find "$STAGE" \( -type f -o -type l \) -exec touch -h -d "@$EPOCH" {} +
find "$STAGE" -type d -exec touch -h -d "@$EPOCH" {} +

# Package file manifest (all files except itself).  Generated after the
# docs and runtime manifest so it can cover them without a circular digest.
package_manifest="$STAGE_PREFIX/share/package-files.manifest"
: >"$package_manifest"
(
    cd "$STAGE"
    find . -mindepth 1 ! -path "./usr/lib/edgeos-frr/$RUNTIME_VERSION/share/package-files.manifest" \
        -printf '%y %m %p\n' | LC_ALL=C sort -k3 |
    while read -r type mode path; do
        case "$type" in
            f)
                sha=$(sha256sum -- "$path" | awk '{print $1}')
                printf '%s %s %s\n' "$sha" "$mode" "${path#./}"
                ;;
            l)
                printf 'symlink - %s -> %s\n' "${path#./}" "$(readlink "$path")"
                ;;
            d)
                printf 'dir - %s\n' "${path#./}"
                ;;
        esac
    done
) >"$package_manifest"
touch -h -d "@$EPOCH" "$package_manifest" "$STAGE_PREFIX/share/edgeos-frr-runtime.manifest"
PACKAGE_FILES_SHA=$(frr_sha256_file "$package_manifest")

# --------------------------------------------------------------- DEBIAN/
DEBIAN="$STAGE/DEBIAN"
mkdir -p "$DEBIAN"
INSTALLED_SIZE=$(du -sk --exclude=DEBIAN "$STAGE" | awk '{print $1}')
cat >"$DEBIAN/control" <<EOF
Package: $PACKAGE_NAME
Version: $PACKAGE_VERSION
Architecture: mipsel
Section: net
Priority: optional
Maintainer: Vadim Petrov <vadim@vadimpetrov.com>
Installed-Size: $INSTALLED_SIZE
Depends: libc6 (>= 2.19), libatomic1, util-linux (>= 2.29)
Description: private FRRouting runtime for EdgeOS 3.0.1 ER-X
 A versioned, privately installed FRRouting $FRR_VERSION runtime for the
 Ubiquiti EdgeRouter X (EdgeOS 3.0.1, Linux 4.14.54-UBNT, mipsel).
 .
 The package distributes mgmtd, zebra, bgpd, staticd, vtysh, libfrr,
 libmgmt_be_nb and the private runtime libraries under
 /usr/lib/edgeos-frr/$RUNTIME_VERSION.  It installs no service unit, starts
 no daemon, creates no network namespace and does not touch EdgeOS
 configuration or stock routing paths.
 .
 Installing this package alone changes only the filesystem.  A consuming
 application owns instance configuration, pathspaces, sockets and service
 lifecycle, and must hold the documented consumer lock while an instance is
 active.
EOF

# Assemble maintainer scripts from the common lifecycle functions.
for script in preinst prerm postinst postrm; do
    {
        printf '#!/bin/sh\n'
        printf '# Generated by the edgeos-frr-runtime product build.\n'
        cat "$BUILD/debian/lifecycle-functions.sh"
        printf '\n'
        cat "$BUILD/debian/$script.body"
    } >"$DEBIAN/$script"
    chmod 0755 "$DEBIAN/$script"
    sh -n "$DEBIAN/$script" || fail "syntax error in $script"
done
touch -d "@$EPOCH" "$DEBIAN"/*
chmod 0644 "$DEBIAN/control"
find "$STAGE" -type d -exec chmod 0755 {} +

# --------------------------------------------------------------- package
step "build the Debian package"
mkdir -p "$OUT/evidence"
DEB="$OUT/${PACKAGE_NAME}_${PACKAGE_VERSION}_mipsel.deb"
rm -f "$DEB"
run_logged dpkg-deb-build \
    dpkg-deb -Z"$DEB_COMPRESSION" --build "$STAGE" "$DEB"
[ -f "$DEB" ] || fail "dpkg-deb did not produce $DEB"

# Reproducible mtime for the archive member itself (dpkg-deb honours
# SOURCE_DATE_EPOCH, but the outer file timestamp is not part of the .deb).
touch -d "@$EPOCH" "$DEB"

# --------------------------------------------------------------- evidence
step "validate the built package and its ELF payload"
"$BUILD/verify-runtime-package.sh" \
    --package "$DEB" \
    --stage "$STAGE" \
    --prefix "$PREFIX" \
    --expected-version "$PACKAGE_VERSION" \
    --target-glibc-max "$TARGET_GLIBC_MAX" \
    --evidence-dir "$OUT/evidence"

# Copy the manifests and the license inventory out of the package.
EXTRACT="$WORK/extract"
frr_safe_rm "$EXTRACT"
mkdir -p "$EXTRACT"
dpkg-deb -x "$DEB" "$EXTRACT"
install -m 0644 "$EXTRACT$PREFIX/share/edgeos-frr-runtime.manifest" \
    "$OUT/${PACKAGE_NAME}_${PACKAGE_VERSION}.runtime.manifest"
install -m 0644 "$EXTRACT$PREFIX/share/payload.manifest" \
    "$OUT/${PACKAGE_NAME}_${PACKAGE_VERSION}.payload.manifest"
install -m 0644 "$EXTRACT$PREFIX/share/package-files.manifest" \
    "$OUT/${PACKAGE_NAME}_${PACKAGE_VERSION}.package-files.manifest"
install -m 0644 "$EXTRACT$PREFIX/share/licenses/LICENSE-INVENTORY.txt" \
    "$OUT/${PACKAGE_NAME}_${PACKAGE_VERSION}.license-inventory.txt"
install -m 0644 "$EXTRACT$PREFIX/share/build-inputs.conf" \
    "$OUT/${PACKAGE_NAME}_${PACKAGE_VERSION}.build-inputs.conf"

# Machine-readable provenance.
cat >"$OUT/${PACKAGE_NAME}_${PACKAGE_VERSION}.build-provenance.txt" <<EOF
package-name=$PACKAGE_NAME
package-version=$PACKAGE_VERSION
architecture=mipsel
source-date-epoch=$EPOCH
frr-version=$FRR_VERSION
frr-commit=$FRR_COMMIT
frr-archive=$(frr_input_get frr-archive)
frr-archive-sha256=$FRR_ARCHIVE_SHA256
patch-0001-sha256=$(frr_input_get patch-0001-sha256)
patch-0002-sha256=$(frr_input_get patch-0002-sha256)
toolchain-image=$(frr_input_get toolchain-image)
toolchain-image-digest=$(frr_input_get toolchain-image-digest)
toolchain-gcc-version=$(frr_input_get toolchain-gcc-version)
toolchain-binutils-version=$(frr_input_get toolchain-binutils-version)
toolchain-sysroot-glibc=$(frr_input_get toolchain-sysroot-glibc)
host-python-version=$(frr_input_get host-python-version)
host-cmake-version=$(frr_input_get host-cmake-version)
runtime-prefix=$PREFIX
target-profile=$TARGET_PROFILE
build-identity=sha256:$BUILD_IDENTITY
payload-manifest-sha256=$PAYLOAD_SHA
package-files-manifest-sha256=$PACKAGE_FILES_SHA
installed-size-kib=$INSTALLED_SIZE
deb-filename=$(basename "$DEB")
deb-sha256=$(frr_sha256_file "$DEB")
EOF

# The alignment test binary and its reported result are qualification inputs,
# not package payload.
install -m 0755 "$FRR_BUILD/tests/lib/.libs/test_mgmt_msg" "$OUT/evidence/test_mgmt_msg.mipsel"
install -m 0644 "$FRR_SRC/tests/lib/test_mgmt_msg.c" "$OUT/evidence/test_mgmt_msg.c"

# Hand the output back to the invoking host user (bind-mounted files are
# otherwise root-owned on the host).
if [ -n "${HOST_UID:-}" ] && [ -n "${HOST_GID:-}" ]; then
    chown -R "$HOST_UID:$HOST_GID" "$OUT" 2>/dev/null || true
    chown -R "$HOST_UID:$HOST_GID" "$WORK" 2>/dev/null || true
fi

step "build complete"
printf 'Debian package: %s\n' "$DEB"
printf 'SHA-256:        %s\n' "$(frr_sha256_file "$DEB")"
printf 'Payload sha256: %s\n' "$PAYLOAD_SHA"
printf 'Build identity: sha256:%s\n' "$BUILD_IDENTITY"
