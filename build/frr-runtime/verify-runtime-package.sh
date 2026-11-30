#!/bin/bash
# shellcheck disable=SC2015,SC2034,SC2181
# Validate an edgeos-frr-runtime Debian package and its ELF payload.
#
# This runs inside the pinned cross environment.  It inspects the actual
# .deb, not a separately staged tree, and writes a machine-readable evidence
# report.  The target loader/runtime check is performed separately by
# test/frr-runtime-qualify.sh.
set -euo pipefail

PACKAGE=
STAGE=
PREFIX=
EXPECTED_VERSION=
TARGET_GLIBC_MAX=2.19
EVIDENCE_DIR=

usage()
{
    cat <<'EOF'
Usage: verify-runtime-package.sh --package FILE --stage DIR --prefix DIR \
       --expected-version VERSION [--target-glibc-max V] --evidence-dir DIR
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --package) PACKAGE=$2; shift 2 ;;
        --stage) STAGE=$2; shift 2 ;;
        --prefix) PREFIX=$2; shift 2 ;;
        --expected-version) EXPECTED_VERSION=$2; shift 2 ;;
        --target-glibc-max) TARGET_GLIBC_MAX=$2; shift 2 ;;
        --evidence-dir) EVIDENCE_DIR=$2; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

[ -n "$PACKAGE" ] && [ -f "$PACKAGE" ] || { echo "missing package" >&2; exit 2; }
[ -n "$STAGE" ] && [ -d "$STAGE" ] || { echo "missing stage" >&2; exit 2; }
[ -n "$PREFIX" ] || { echo "missing prefix" >&2; exit 2; }
[ -n "$EXPECTED_VERSION" ] || { echo "missing version" >&2; exit 2; }
[ -n "$EVIDENCE_DIR" ] || EVIDENCE_DIR=$(mktemp -d)
mkdir -p "$EVIDENCE_DIR"

REPORT="$EVIDENCE_DIR/package-validation.txt"
ELFREPORT="$EVIDENCE_DIR/elf-validation.txt"
: >"$REPORT"
: >"$ELFREPORT"
FAILED=0

pass() { printf 'PASS  %s\n' "$*" >>"$REPORT"; }
fail() { printf 'FAIL  %s\n' "$*" >>"$REPORT"; FAILED=$((FAILED + 1)); }
note() { printf 'INFO  %s\n' "$*" >>"$REPORT"; }
elf()  { printf '%s\n' "$*" >>"$ELFREPORT"; }

[ -n "${PACKAGE##*/}" ] || { echo "invalid package path" >&2; exit 2; }

PKG_NAME=$(dpkg-deb -f "$PACKAGE" Package)
PKG_VERSION=$(dpkg-deb -f "$PACKAGE" Version)
PKG_ARCH=$(dpkg-deb -f "$PACKAGE" Architecture)
PKG_DEPENDS=$(dpkg-deb -f "$PACKAGE" Depends)
PKG_PROVIDES=$(dpkg-deb -f "$PACKAGE" Provides 2>/dev/null || true)
PKG_INSTALLED=$(dpkg-deb -f "$PACKAGE" Installed-Size)
PKG_SECTION=$(dpkg-deb -f "$PACKAGE" Section)
PKG_MAINTAINER=$(dpkg-deb -f "$PACKAGE" Maintainer)
PKG_DESCRIPTION=$(dpkg-deb -f "$PACKAGE" Description)

note "package=$PACKAGE"
note "size-bytes=$(stat -c %s "$PACKAGE")"
note "sha256=$(sha256sum "$PACKAGE" | awk '{print $1}')"

[ "$PKG_NAME" = edgeos-frr-runtime ] && pass "package name" || fail "package name: $PKG_NAME"
[ "$PKG_VERSION" = "$EXPECTED_VERSION" ] && pass "package version" || fail "package version: $PKG_VERSION"
[ "$PKG_ARCH" = mipsel ] && pass "architecture mipsel" || fail "architecture: $PKG_ARCH"
[ "$PKG_SECTION" = net ] && pass "section net" || fail "section: $PKG_SECTION"
[ -n "$PKG_MAINTAINER" ] && pass "maintainer present" || fail "maintainer missing"
[ -n "$PKG_DESCRIPTION" ] && pass "description present" || fail "description missing"
case "$PKG_INSTALLED" in
    ''|*[!0-9]*) fail "installed size is not numeric: $PKG_INSTALLED" ;;
    *) pass "installed size: $PKG_INSTALLED KiB" ;;
esac

for dep in 'libc6 (>= 2.19)' libatomic1 'util-linux (>= 2.29)'; do
    case "$PKG_DEPENDS" in
        *"$dep"*) pass "dependency: $dep" ;;
        *) fail "missing dependency: $dep (have: $PKG_DEPENDS)" ;;
    esac
done
case "$PKG_DEPENDS" in
    *frr*|*quagga*|*vyatta-cfg*) fail "unexpected routing/config dependency: $PKG_DEPENDS" ;;
    *) pass "no FRR, Quagga or EdgeOS configuration dependency" ;;
esac
case "$PKG_PROVIDES" in
    *edgeos-frr-runtime-abi*) fail "premature ABI virtual package declaration: $PKG_PROVIDES" ;;
    *) pass "no premature ABI virtual package declaration" ;;
esac

# --------------------------------------------------------------- file list
LIST=$(mktemp)
trap 'rm -f "$LIST"' EXIT
dpkg-deb -c "$PACKAGE" >"$LIST"
[ -s "$LIST" ] && pass "archive file list is non-empty" || fail "archive file list is empty"

FORBIDDEN='usr/lib/frr|usr/bin/vtysh|etc/frr|var/run/frr|var/lib/frr|lib/mipsel-linux-gnu|usr/lib/mipsel-linux-gnu|lib/systemd|etc/systemd|etc/init.d|etc/cron|opt/vyatta|config/config.boot|usr/sbin/zebra|usr/sbin/bgpd'
if awk '{print $6}' "$LIST" | grep -Eq "^($FORBIDDEN)(/|$)"; then
    fail "package contains a forbidden stock path"
    awk '{print $6}' "$LIST" | grep -E "^($FORBIDDEN)(/|$)" >>"$REPORT"
else
    pass "no stock EdgeOS, FRR, systemd or global library path"
fi

if awk '{print $6}' "$LIST" | grep -Eq '(^|/)\.\.(/|$)'; then
    fail "archive contains a parent-directory path"
else
    pass "no parent-directory paths"
fi

UNEXPECTED=$(awk '{print $6}' "$LIST" |
    grep -Ev '^\./?$|^\./(usr|usr/lib|usr/lib/edgeos-frr|usr/lib/edgeos-frr/[^/]+|usr/share|usr/share/doc|usr/share/doc/edgeos-frr-runtime)(/.*)?$' || true)
if [ -n "$UNEXPECTED" ]; then
    fail "package contains paths outside the private prefix and package documentation"
    printf '%s\n' "$UNEXPECTED" >>"$REPORT"
else
    pass "all paths are inside the private prefix or package documentation"
fi

DUPES=$(awk '{print $6}' "$LIST" | sort | uniq -d)
[ -z "$DUPES" ] && pass "no duplicate archive paths" || fail "duplicate archive paths: $DUPES"

# Package-owned executable set.
for exe in mgmtd zebra bgpd staticd vtysh edgeos-frr-runtime-hold; do
    if awk -v p="./${PREFIX#/}/bin/$exe" '$6 == p { found=1 } END { exit !found }' "$LIST"; then
        pass "runtime executable: $exe"
    else
        fail "missing runtime executable: $exe"
    fi
done

# Exactly the selected daemons; no accidental daemon payload.
ACTUAL_DAEMONS=$(awk -v p="./${PREFIX#/}/bin/" '
    index($6, p) == 1 { n=split($6, a, "/"); print a[n] }
' "$LIST" | LC_ALL=C sort | tr '\n' ' ')
ACTUAL_DAEMONS=$(printf '%s\n' "$ACTUAL_DAEMONS" | xargs)
if [ "$ACTUAL_DAEMONS" = "bgpd edgeos-frr-runtime-hold mgmtd staticd vtysh zebra" ]; then
    pass "selected runtime executable set: $ACTUAL_DAEMONS"
else
    fail "unexpected runtime executable set: $ACTUAL_DAEMONS"
fi

for lib in libfrr.so.0.0.0 libfrr.so.0 libmgmt_be_nb.so.0.0.0 libmgmt_be_nb.so.0 \
           libyang.so.3 libjson-c.so.2 libpcre2-8.so.0 libreadline.so.8 \
           libncursesw.so.6 libtinfow.so.6; do
    if awk -v p="./${PREFIX#/}/lib/$lib" '$6 == p { found=1 } END { exit !found }' "$LIST"; then
        pass "private library: $lib"
    else
        fail "missing private library: $lib"
    fi
done

# Current pointer.
CURRENT_TARGET=$(readlink "$STAGE/usr/lib/edgeos-frr/current" 2>/dev/null || true)
[ "$CURRENT_TARGET" = "${PREFIX##*/}" ] && pass "current pointer -> $CURRENT_TARGET" ||
    fail "current pointer is '$CURRENT_TARGET'"

# Docs and licenses.
for f in copyright README.Debian changelog.Debian.gz LICENSE-INVENTORY.txt; do
    [ -f "$STAGE/usr/share/doc/edgeos-frr-runtime/$f" ] &&
        pass "documentation: $f" || fail "missing documentation: $f"
done
[ -d "$STAGE$PREFIX/share/licenses" ] && pass "runtime license directory" ||
    fail "missing runtime license directory"
[ -L "$STAGE/usr/share/doc/edgeos-frr-runtime/licenses" ] &&
    pass "documentation license symlink" || fail "missing documentation license symlink"

# No service registration or auto-start hooks.
if awk '{print $6}' "$LIST" | grep -Eq '\.(service|socket|timer|target)$'; then
    fail "package contains a service unit"
else
    pass "no service units"
fi
if grep -Eq 'systemctl|invoke-rc\.d|start-stop-daemon|update-rc\.d|service[[:space:]]' \
        "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/preinst" \
        "$STAGE/DEBIAN/prerm" "$STAGE/DEBIAN/postrm" 2>/dev/null; then
    fail "maintainer scripts reference service management"
else
    pass "maintainer scripts do not start services"
fi
if grep -Eq 'modprobe|ip[[:space:]]+netns|iptables|ip6tables|ip[[:space:]]+route' \
        "$STAGE/DEBIAN/postinst" "$STAGE/DEBIAN/preinst" \
        "$STAGE/DEBIAN/prerm" "$STAGE/DEBIAN/postrm" 2>/dev/null; then
    fail "maintainer scripts touch kernel/network state"
else
    pass "maintainer scripts do not touch kernel or network state"
fi

# Conffiles would imply package-managed configuration; the runtime owns none.
if dpkg-deb -I "$PACKAGE" | grep -q '^ Conffiles:'; then
    fail "package declares conffiles"
else
    pass "no conffiles"
fi

# Ownership and modes from the archive listing.  dpkg-deb -c prints
#   -rwxr-xr-x root/root  size date path
BAD_MODE=$(awk 'substr($1,1,1) != "l" && (substr($1,4,1) ~ /[sS]/ || substr($1,7,1) ~ /[sS]/ || substr($1,9,1) == "w") { print $1, $6 }' "$LIST")
[ -z "$BAD_MODE" ] && pass "no setuid/setgid/world-writable entries" ||
    fail "unsafe modes: $BAD_MODE"
BAD_OWNER=$(awk '$2 != "root/root" { print $2, $6 }' "$LIST")
[ -z "$BAD_OWNER" ] && pass "all entries owned by root/root" ||
    fail "non-root ownership: $BAD_OWNER"

# Maintainer scripts must exist, be POSIX sh syntax, and use the guard.
for script in preinst prerm postinst postrm; do
    if [ -f "$STAGE/DEBIAN/$script" ] && sh -n "$STAGE/DEBIAN/$script" 2>/dev/null; then
        pass "maintainer script syntax: $script"
    else
        fail "maintainer script syntax: $script"
    fi
done
for script in preinst prerm; do
    if grep -q 'frr_lifecycle_begin' "$STAGE/DEBIAN/$script"; then
        pass "consumer guard in $script"
    else
        fail "consumer guard missing from $script"
    fi
done
for script in postinst postrm; do
    if grep -q 'frr_lifecycle_end' "$STAGE/DEBIAN/$script"; then
        pass "consumer guard release in $script"
    else
        fail "consumer guard release missing from $script"
    fi
done

# --------------------------------------------------------------- ELF check
STAGE_PREFIX="$STAGE$PREFIX"
mapfile -t ELF_FILES < <(
    find "$STAGE_PREFIX/bin" "$STAGE_PREFIX/lib" -type f -print |
        LC_ALL=C sort
)
[ "${#ELF_FILES[@]}" -gt 0 ] && pass "ELF payload is non-empty" ||
    fail "ELF payload is empty"

PROVIDED=$(mktemp)
ALLOWED=$(mktemp)
trap 'rm -f "$LIST" "$PROVIDED" "$ALLOWED"' EXIT
for f in "$STAGE_PREFIX"/lib/*.so.*; do
    [ -f "$f" ] || continue
    soname=$(mipsel-linux-gnu-readelf -d "$f" 2>/dev/null |
        awk '/\(SONAME\)/ { gsub(/\[|\]/, "", $NF); print $NF; exit }')
    [ -n "$soname" ] && printf '%s\n' "$soname" >>"$PROVIDED"
done
cat >"$ALLOWED" <<'EOF'
libc.so.6
libm.so.6
libpthread.so.0
librt.so.1
libdl.so.2
libcrypt.so.1
libatomic.so.1
libgcc_s.so.1
ld.so.1
EOF

elf "edgeos-frr-runtime ELF and ABI validation"
elf "==========================================="
elf ""

MAX_GLIBC=0
for f in "${ELF_FILES[@]}"; do
    rel=${f#"$STAGE"}
    elf "--- $rel"
    if ! file "$f" | grep -q 'ELF'; then
        case "$rel" in
            "$PREFIX/bin/edgeos-frr-runtime-hold")
                pass "non-ELF lifecycle helper: $rel"
                ;;
            *)
                fail "unexpected non-ELF file in the runtime payload: $rel"
                ;;
        esac
        continue
    fi
    if ! file "$f" | grep -q 'ELF 32-bit LSB'; then
        fail "not ELF32 LSB: $rel"
        continue
    fi
    pass "ELF32 LSB: $rel"

    HDR=$(mipsel-linux-gnu-readelf -h "$f")
    printf '%s\n' "$HDR" >>"$ELFREPORT"
    case "$HDR" in
        *"Class:                             ELF32"*) ;;
        *) fail "ELF class is not ELF32: $rel" ;;
    esac
    case "$HDR" in
        *"Data:                              2's complement, little endian"*) ;;
        *) fail "ELF is not little-endian: $rel" ;;
    esac
    case "$HDR" in
        *"Machine:                           MIPS R3000"*) ;;
        *) fail "ELF machine is not MIPS R3000: $rel" ;;
    esac
    case "$HDR" in
        *o32*) ;;
        *) fail "ELF flags do not declare o32: $rel" ;;
    esac
    case "$HDR" in
        *mips32r2*) ;;
        *) fail "ELF flags do not declare mips32r2: $rel" ;;
    esac

    ATTR=$(mipsel-linux-gnu-readelf -A "$f" 2>/dev/null || true)
    printf '%s\n' "$ATTR" >>"$ELFREPORT"
    case "$ATTR" in
        *"Hard float"*) ;;
        *) fail "ELF does not declare hard-float FP ABI: $rel" ;;
    esac
    case "$ATTR" in
        *FPXX*|*"Any FPU"*) ;;
        *) fail "ELF does not declare FPXX/Any FPU: $rel" ;;
    esac

    case "$rel" in
        "$PREFIX/bin/"*)
            INTERP=$(mipsel-linux-gnu-readelf -l "$f" |
                sed -n 's/.*Requesting program interpreter: \(.*\)\]/\1/p' | head -1)
            [ "$INTERP" = /lib/ld.so.1 ] && pass "interpreter /lib/ld.so.1: $rel" ||
                fail "unexpected interpreter '$INTERP': $rel"
            ;;
    esac

    GLIBC_MAX=$(mipsel-linux-gnu-readelf --version-info "$f" 2>/dev/null |
        grep -oE 'GLIBC_[0-9.]+' | sed 's/^GLIBC_//' | sort -Vu | tail -1)
    if [ -n "$GLIBC_MAX" ]; then
        elf "GLIBC max: $GLIBC_MAX"
        if [ "$(printf '%s\n%s\n' "$GLIBC_MAX" "$TARGET_GLIBC_MAX" | sort -V | tail -1)" = "$TARGET_GLIBC_MAX" ]; then
            pass "GLIBC <= $TARGET_GLIBC_MAX: $rel"
        else
            fail "GLIBC $GLIBC_MAX > $TARGET_GLIBC_MAX: $rel"
        fi
        if [ "$(printf '%s\n%s\n' "$GLIBC_MAX" "$MAX_GLIBC" | sort -V | tail -1)" = "$GLIBC_MAX" ]; then
            MAX_GLIBC=$GLIBC_MAX
        fi
    fi

    DYN=$(mipsel-linux-gnu-readelf -d "$f" 2>/dev/null || true)
    printf '%s\n' "$DYN" >>"$ELFREPORT"
    NEEDED=$(printf '%s\n' "$DYN" |
        sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
    while IFS= read -r need; do
        [ -n "$need" ] || continue
        if grep -qxF "$need" "$PROVIDED" || grep -qxF "$need" "$ALLOWED"; then
            pass "NEEDED $need: $rel"
        else
            fail "unresolved NEEDED $need: $rel"
        fi
    done <<EOF
$NEEDED
EOF
    RUNPATH=$(printf '%s\n' "$DYN" |
        sed -n 's/.*(RUNPATH).*\[\(.*\)\]/\1/p;s/.*(RPATH).*\[\(.*\)\]/\1/p')
    if [ -n "$RUNPATH" ]; then
        elf "RUNPATH: $RUNPATH"
        IFS=: read -r -a rp <<<"$RUNPATH"
        for p in "${rp[@]}"; do
            [ -z "$p" ] && continue
            case "$p" in
                "$PREFIX/lib") ;;
                *) fail "non-private RUNPATH '$p': $rel" ;;
            esac
        done
        case "$RUNPATH" in
            */build/*|*/src/*) fail "build-path leakage in RUNPATH: $rel" ;;
        esac
        case "$rel" in
            "$PREFIX/bin/"*|"$PREFIX/lib/libfrr.so.0.0.0"|"$PREFIX/lib/libmgmt_be_nb.so.0.0.0"|"$PREFIX/lib/libreadline.so.8.2")
                case ":$RUNPATH:" in
                    *":$PREFIX/lib:"*) ;;
                    *) fail "private RUNPATH missing: $rel" ;;
                esac
                ;;
        esac
    else
        case "$rel" in
            "$PREFIX/bin/"*|"$PREFIX/lib/libfrr.so.0.0.0"|"$PREFIX/lib/libmgmt_be_nb.so.0.0.0"|"$PREFIX/lib/libreadline.so.8.2")
                fail "private RUNPATH missing: $rel"
                ;;
            *) elf "RUNPATH: none" ;;
        esac
    fi
    elf ""
done

[ "$MAX_GLIBC" != 0 ] && pass "highest required GLIBC: $MAX_GLIBC" ||
    fail "could not determine highest required GLIBC"

# Runtime helper is a script, not an ELF; check its safety properties.
HELPER="$STAGE$PREFIX/bin/edgeos-frr-runtime-hold"
if [ -f "$HELPER" ]; then
    sh -n "$HELPER" && pass "lifecycle helper syntax" || fail "lifecycle helper syntax"
    if grep -Eq '(^|[^[:alnum:]_])(eval|source)[[:space:]]' "$HELPER"; then
        fail "lifecycle helper evaluates manifest content"
    else
        pass "lifecycle helper does not evaluate manifest content"
    fi
else
    fail "lifecycle helper missing"
fi

# Manifest parse and required keys.
MANIFEST="$STAGE$PREFIX/share/edgeos-frr-runtime.manifest"
if [ -f "$MANIFEST" ]; then
    pass "runtime manifest present"
    for key in runtime-format package-version frr-version frr-commit build-identity \
               architecture isa abi float-abi interpreter glibc-max-required \
               runtime-prefix bin-dir lib-dir yang-dir config-dir \
               daemons management-executables run-dir pathspace-run-dir \
               pathspace-libstate-dir payload-manifest payload-manifest-sha256 \
               package-files-manifest lifecycle-helper target-profile \
               supported-mode no-mgmtd-fallback qualified-capabilities \
               unqualified-capabilities; do
        if awk -v k="$key" '
            { eq = index($0, "="); if (eq && substr($0, 1, eq - 1) == k) found = 1 }
            END { exit !found }
        ' "$MANIFEST"; then
            pass "manifest key: $key"
        else
            fail "manifest key missing: $key"
        fi
    done
    if grep -Eq '[;&|$`"'"'"'<>]' "$MANIFEST"; then
        fail "runtime manifest contains shell metacharacters"
    else
        pass "runtime manifest is data-only"
    fi
    grep -qx 'supported-mode=coherent-mgmtd' "$MANIFEST" &&
        pass "supported mode is coherent mgmtd" || fail "supported mode is not coherent mgmtd"
    grep -qx 'no-mgmtd-fallback=forbidden' "$MANIFEST" &&
        pass "no-mgmtd fallback is forbidden" || fail "no-mgmtd fallback is not forbidden"
    VERIFIED_PAYLOAD=$(awk -F= '$1 == "payload-manifest-sha256" { print $2 }' "$MANIFEST")
    ACTUAL_PAYLOAD=$(sha256sum "$STAGE$PREFIX/share/payload.manifest" | awk '{print $1}')
    [ "$VERIFIED_PAYLOAD" = "$ACTUAL_PAYLOAD" ] &&
        pass "payload manifest digest" || fail "payload manifest digest mismatch"
else
    fail "runtime manifest missing"
fi

# Package file manifest must not be empty and must cover the runtime manifest.
PACKAGE_MANIFEST="$STAGE$PREFIX/share/package-files.manifest"
if [ -s "$PACKAGE_MANIFEST" ]; then
    pass "package file manifest present"
    if grep -q "usr/lib/edgeos-frr/${PREFIX##*/}/share/edgeos-frr-runtime.manifest" \
            "$PACKAGE_MANIFEST"; then
        pass "package file manifest covers the runtime manifest"
    else
        fail "package file manifest does not cover the runtime manifest"
    fi
else
    fail "package file manifest missing"
fi

# Summary.
{
    printf '\n'
    printf 'MAX_GLIBC=%s\n' "$MAX_GLIBC"
    printf 'TARGET_GLIBC_MAX=%s\n' "$TARGET_GLIBC_MAX"
    printf 'PACKAGE_SHA256=%s\n' "$(sha256sum "$PACKAGE" | awk '{print $1}')"
    printf 'PACKAGE_SIZE_BYTES=%s\n' "$(stat -c %s "$PACKAGE")"
    printf 'INSTALLED_SIZE_KIB=%s\n' "$PKG_INSTALLED"
    if [ "$FAILED" -eq 0 ]; then
        printf 'RESULT=PASS\n'
    else
        printf 'RESULT=FAIL\n'
        printf 'FAILURES=%s\n' "$FAILED"
    fi
} >>"$REPORT"

if [ "$FAILED" -ne 0 ]; then
    cat "$REPORT" >&2
    exit 1
fi
cat "$REPORT"
