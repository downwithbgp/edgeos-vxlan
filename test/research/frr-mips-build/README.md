# FRR 10.7.1 mipsel build harness

Reproducible cross-build of FRR 10.7.1 for the EdgeOS 3.0.1 `mipsel` ABI.

## Prerequisites

* Docker image `lochnair/debian-crossenv:mipsel` (Debian 9.13, GCC 6.3.0,
  glibc 2.24, `mipsel-linux-gnu` cross toolchain).
* FRR source at tag `frr-10.7.1`, commit
  `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`.
* Source archives listed in `sources.sha256` in `EVPN_MIPS_SRC_DIR`.
* Host Python 3.8+ for FRR's clippy/xref tooling.  `build-host-python.sh`
  builds Python 3.8.18 from source; the image's Python 3.5 cannot parse
  `xref2vtysh.py` (f-strings).
* `libssl-dev`, `zlib1g-dev`, `libffi-dev`, `libbz2-dev`, `libreadline-dev`,
  `libsqlite3-dev`, `liblzma-dev`, `uuid-dev` for the host Python build.
* `qemu-mipsel-static` 8.2.x and a retained EdgeOS 3.0.1 userspace rootfs for
  the runtime harness.

## Source acquisition

```bash
mkdir -p /mips-src
curl -L -o /mips-src/pcre2-10.42.tar.gz \
  https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.42/pcre2-10.42.tar.gz
curl -L -o /mips-src/json-c-0.12.1-github.tar.gz \
  https://github.com/json-c/json-c/archive/refs/tags/json-c-0.12.1-20160607.tar.gz
curl -L -o /mips-src/libyang-3.13.6.tar.gz \
  https://github.com/CESNET/libyang/archive/refs/tags/v3.13.6.tar.gz
curl -L -o /mips-src/cmake-3.31.6-linux-x86_64.tar.gz \
  https://github.com/Kitware/CMake/releases/download/v3.31.6/cmake-3.31.6-linux-x86_64.tar.gz
curl -L -o /mips-src/readline-8.2.tar.gz \
  https://ftp.gnu.org/gnu/readline/readline-8.2.tar.gz
curl -L -o /mips-src/ncurses-6.4.tar.gz \
  https://ftp.gnu.org/gnu/ncurses/ncurses-6.4.tar.gz
curl -L -o /mips-src/Python-3.8.18.tgz \
  https://www.python.org/ftp/python/3.8.18/Python-3.8.18.tgz
```

The authoritative FRR source is a git checkout at the pinned commit; the build
script verifies it and rejects any other revision:

```bash
git clone https://github.com/FRRouting/frr.git "$FRR_SRC"
git -C "$FRR_SRC" checkout f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1
```

`EVPN_FRR_SRC` defaults to `/frr-src`.  The GitHub tag archive hash is recorded
in `sources.sha256` for provenance, but the git commit is authoritative.

## Build

Inside a container started with the source and repository mounted:

```bash
docker run --rm -it \
  -v "$PWD:/repo" -v "$MIPS_SRC:/mips-src:ro" -v "$FRR_SRC:/frr-src:ro" \
  lochnair/debian-crossenv:mipsel bash

cd /repo/test/research/frr-mips-build
./build-host-python.sh
./build-deps.sh

# Reproduce the upstream --disable-vtysh failure (expected non-zero make).
EVPN_MIPS_BUILD_MODE=blocker ./build-frr.sh

# Supported build.
EVPN_MIPS_BUILD_MODE=vtysh ./build-frr.sh

# Coherent VTYSH + MGMTd build with the portability patches applied.
EVPN_MIPS_BUILD_MODE=mgmtd \
  EVPN_MIPS_PATCH_DIR=/repo/test/research/frr-mips-align/patches \
  ./build-frr.sh
```

The supported `vtysh` build installs to `EVPN_MIPS_DESTDIR` (default
`/mips-build/frr-rootfs`); the `mgmtd` build defaults to
`/mips-build/frr-rootfs-mgmtd`. Both log to `EVPN_MIPS_LOG_DIR` (default
`/mips-build/logs`) with a mode-specific prefix. `EVPN_MIPS_PATCH_DIR` is
optional and applies `*.patch` with `patch -p1` before bootstrap.

## Output

* `bgpd`, `zebra`, `vtysh`, `libfrr.so.0.0.0` under the DESTDIR; the `mgmtd`
  mode also installs `mgmtd` and `libmgmt_be_nb.so.0.0.0`.
* No FRR source patch is applied unless `EVPN_MIPS_PATCH_DIR` is set.
* The research build uses `--enable-user=root --enable-group=root` and
  `--disable-capabilities` for the lab rootfs.  A production deployment must
  use the `frr` user, capabilities and a service lifecycle.

## Known build limitations

* `--disable-vtysh` is a broken upstream configuration; see the main record.
* `--disable-mgmtd` is not a usable production configuration: it leaves the
  northbound notification loop against a missing backend. The `mgmtd` mode is
  the supported coherent configuration.
* The cross kernel headers are 4.9.25; the target kernel is 4.14.54-UBNT.
* The target glibc patch level is `2.24-11+deb9u4`; the sysroot is `2.24-10`.
  Symbol-version compatibility is verified; patch-level behavior is not.
