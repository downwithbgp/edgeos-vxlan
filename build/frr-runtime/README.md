# edgeos-frr-runtime product build

This directory builds the `edgeos-frr-runtime` Debian binary package: a
private, versioned FRRouting 10.7.1 runtime for EdgeOS 3.0.1 on the
EdgeRouter X (ER-e50, MIPS32r2/o32/FPXX, glibc 2.24).

The build is a product build, not a research harness.  It consumes only the
pinned inputs in `inputs.conf`, `sources.sha256` and `build-tools.sha256`;
it does not depend on a previous research build tree, a staged tarball or
the network.

## Inputs

The source cache must contain the archives named in `sources.sha256` at the
repository root of the cache, and the Debian 9 build-tool packages named in
`build-tools.sha256` under `build-tools/`:

```text
<cache>/
  frr-10.7.1-github.tar.gz
  pcre2-10.42.tar.gz
  json-c-0.12.1-github.tar.gz
  libyang-3.13.6.tar.gz
  cmake-3.31.6-linux-x86_64.tar.gz
  ncurses-6.4.tar.gz
  readline-8.2.tar.gz
  Python-3.8.18.tgz
  build-tools/
    autoconf_2.69-10_all.deb
    ...
```

The upstream archives are verified against `sources.sha256`; the local
build-tool packages are verified against `build-tools.sha256`.  A digest
mismatch fails the build before any compilation.

FRR source acquisition (the git commit in `inputs.conf` is authoritative):

```sh
git clone https://github.com/FRRouting/frr.git "$FRR_SRC"
git -C "$FRR_SRC" checkout f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1
git -C "$FRR_SRC" archive --format=tar.gz \
    --prefix=frr-frr-10.7.1/ v10.7.1 >frr-10.7.1-github.tar.gz
```

The pinned archive digest must match
`6aaf9d89deb94eeda6acceaa6fe48d8cd365d0908231e58f628538ff49696fc4`.

Dependency archives are acquired from their pinned upstream releases; the
exact URLs used by the research build are recorded in
`test/research/frr-mips-build/README.md`.  The JSON-C input is the GitHub
`json-c-0.12.1-20160607` archive, not the S3 release tarball; both have the
same source version but different bytes.

The Debian 9 build-tool packages are acquired in a Debian 9 environment
with:

```sh
apt-get download m4 autoconf automake libtool bison flex pkg-config \
    autotools-dev libltdl7 libglib2.0-0 libsigsegv2 libbison-dev
```

The versions and digests in `build-tools.sha256` are the qualified set; the
build installs them with `dpkg --unpack` + `dpkg --configure -a` inside the
disposable container.

## Build

From the repository root:

```sh
./scripts/build-frr-runtime.sh \
    --source-cache /path/to/source-cache \
    --output-dir /path/to/empty-artifact-dir
```

The source revision is materialized with `git archive` from `HEAD` (or
`--source-rev`).  A dirty tracked tree is rejected for `HEAD`.  The build
runs in the digest-pinned image from `inputs.conf`, with `--network none`.
The host Docker image must already be present; the build never pulls a
floating tag:

```sh
docker pull lochnair/debian-crossenv:mipsel@sha256:91cbaa3d5fbacdc69c848a5b9e5b66c38204f94fad3fb65746a09e473af5bc40
```

Output (illustrative names):

```text
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1_mipsel.deb
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1.runtime.manifest
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1.payload.manifest
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1.package-files.manifest
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1.license-inventory.txt
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1.build-inputs.conf
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1.build-provenance.txt
edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1_corresponding-source.tar.gz
edgeos-vxlan-source_<commit>.tar.gz
evidence/
SHA256SUMS
```

Large inputs and output remain outside Git.

## Payload selection

Included: `mgmtd`, `zebra`, `bgpd`, `staticd`, `vtysh`, `libfrr`,
`libmgmt_be_nb`, `libyang`, `json-c`, `pcre2`, `readline`, `ncursesw`,
`tinfow`, the FRR YANG modules, the runtime-consumer helper and the license
texts.

Excluded: every other FRR daemon (not compiled), `watchfrr` (the consumer
owns instance supervision; a second supervisor is not part of the v1
contract), FRR documentation, headers, static libraries, libtool archives,
pkg-config metadata and test programs.

The build uses `--enable-vtysh --enable-mgmtd --disable-capabilities
--enable-user=root --enable-group=root`.  The root baseline is the
physically qualified configuration; a dedicated-user/capability variant is
evaluated separately and is not the package default.

## Reproducibility

Build inputs are normalized through `SOURCE_DATE_EPOCH`
(1795996800, matching `debian/changelog`), `LC_ALL=C`, `TZ=UTC`, a fixed
absolute runtime prefix and `-ffile-prefix-map`/`-fdebug-prefix-map` for
the build and source trees.  The payload is stripped with the target
`strip`, all staged mtimes are normalized, and the `.deb` is built with
`dpkg-deb -Zgzip`.

`./scripts/verify-frr-runtime-reproducible.sh` runs two independent builds
in different paths and compares the package and every artifact.

## Scope

This directory is IX-B product implementation.  It does not install a
service, start a daemon, create a namespace, publish an artifact or change
the existing static VXLAN packages.  Physical ER-X qualification remains an
IX-D gate.
