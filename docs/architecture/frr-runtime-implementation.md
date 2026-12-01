# edgeos-frr-runtime — Phase IX-B implementation record

**Status:** Phase IX-B implementation, 2026-11-30.  Local branch only; no
push, tag, merge, publication or hardware session.
**Repository baseline:** `origin/main`
`46dcfe001cf1be3695d2b2aff64bddc0c2d875b2` (merge of PR #22; the accepted
IX-A head `e0e7ef879dd6e458173ef5062871db13a2f9c947` is an ancestor).
**Branch:** `feat/edgeos-frr-runtime`.
**Target:** EdgeRouter X (`ER-e50`), EdgeOS 3.0.1 build 5862409, Linux
`4.14.54-UBNT`, MIPS32r2 little-endian o32 FPXX, glibc 2.24.
**Evidence classes:** `I` implementation, `A` automated off-device, `S`
simulated/emulated target userspace, `N` Linux namespace, `H` physical
hardware (none in this phase), `—` not exercised.  QEMU and namespace
results are not physical ER-X qualification.

## 1. Result summary

Phase IX-B produced a real `edgeos-frr-runtime` Debian binary package built
from pinned inputs, a runtime-consumer contract, a package lifecycle guard,
an off-device target-compatible lifecycle suite and a package-installed
control-plane qualification.  The package installs a private FRR 10.7.1
runtime and starts nothing.

The following are implemented and executed in this phase:

* a digest-pinned cross-build environment and a machine-readable input
  manifest with source, patch, toolchain, sysroot, flag and reproducibility
  identities;
* a two-patch downstream carry of the retained MGMTd alignment correction
  and regression test, byte-identical to the research identities;
* a product build that stages exactly `mgmtd`, `zebra`, `bgpd`, `staticd`,
  `vtysh`, `libfrr`, `libmgmt_be_nb`, the private dependency closure, the
  FRR YANG modules and the license material;
* a static key=value runtime-consumer contract and the
  `edgeos-frr-runtime-hold` lifecycle helper;
* a shared/exclusive-lock plus transaction-marker guard in the Debian
  maintainer scripts;
* target-compatible `dpkg` installation, upgrade, removal and purge tests;
* a package-installed MIPS control-plane qualification for mgmtd, zebra,
  bgpd, vtysh, IPv6 BGP and EVPN type 2/3 with an independent GoBGP peer;
* a two-build reproducibility comparison;
* a corresponding-source archive and a component license inventory.

Physical installation, boot behavior, vendor-kernel FDB programming and
hardware resource qualification remain IX-D gates.

## 2. Package build architecture

The build has one entry point:

```sh
./scripts/build-frr-runtime.sh \
    --source-cache /path/to/pinned-cache \
    --output-dir /path/to/empty-artifacts
```

Implementation lives in `build/frr-runtime/`:

| Path | Purpose |
|---|---|
| `inputs.conf` | Data-only pinned build inputs: versions, commits, patch identities, image digest, paths and epoch. |
| `sources.sha256` | Upstream source archive digests. |
| `build-tools.sha256` | Debian 9 amd64 build-tool package digests. |
| `patches/` | The two retained MGMTd alignment patches. |
| `Dockerfile` | Digest-pinned Debian 9.13 mipsel cross environment. |
| `lib.sh` | Strict input/manifest parsers and build helpers. |
| `build-in-container.sh` | Clean in-container build, staging, manifests and package assembly. |
| `verify-runtime-package.sh` | Independent package/ELF/ABI verifier. |
| `make-source-archive.sh` | Deterministic corresponding-source archive. |
| `verify-source-archive.sh` | Cross-checks the built package against its corresponding-source archive. |
| `debian/` | Control inputs, changelog, copyright, README and maintainer-script bodies. |
| `tools/edgeos-frr-runtime-hold.sh` | Consumer lifecycle helper. |

`scripts/verify-frr-runtime-reproducible.sh` performs the independent
two-build comparison.

The host materialises the repository with `git archive`; the container has
no network, mounts the source and input cache read-only, and builds in a
fixed `/build` path.  It does not consume a previous research build tree or
a staged tarball.

## 3. Source, patch and toolchain identities

| Input | Identity |
|---|---|
| FRR | 10.7.1, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` |
| FRR archive | `frr-10.7.1-github.tar.gz`, SHA-256 `6aaf9d89deb94eeda6acceaa6fe48d8cd365d0908231e58f628538ff49696fc4` |
| Patch 0001 | `0001-lib-mgmt_msg-avoid-unaligned-send-side-header-store.patch`, SHA-256 `c5a3d748e4f441b53f9e71ef9473175ad75d561c48a9676da200f0715c4a28eb` |
| Patch 0002 | `0002-tests-lib-add-mgmt_msg-send-path-serialization-test.patch`, SHA-256 `b54037ff271a46cc6c36c9d68fcfcfa0f42dd7c5a5b50879e9dedfee91d42df7` |
| pcre2 | 10.42, `c33b418e…` |
| json-c | 0.12.1 GitHub archive, `989e09b9…` |
| libyang | 3.13.6, `5cd5018f…` |
| ncurses | 6.4, `6931283d…` |
| readline | 8.2, `3feb7171…` |
| Host Python | 3.8.18, `7c5df68b…` |
| Host CMake | 3.31.6, `5a1133ff…` |
| Cross image | `lochnair/debian-crossenv:mipsel@sha256:91cbaa3d5fbacdc69c848a5b9e5b66c38204f94fad3fb65746a09e473af5bc40` |
| Cross GCC | 6.3.0-18cross1 |
| Cross binutils | 2.28-5+deb9u1 |
| Cross sysroot glibc | 2.24-10cross1 |
| Target glibc | 2.24-11+deb9u4 |

The patch copies in `build/frr-runtime/patches/` are byte-identical to the
retained research files; `test/unit-frr-runtime.sh` enforces the identity.
No upstream source tree, sysroot or generated binary is committed.

The pinned Debian 9 build tools are installed from local `.deb` files with
`dpkg --unpack` + `dpkg --configure -a`; the base image has no network
access during the build.

## 4. Configure, compiler and linker flags

The product configure is:

```text
--host=mipsel-linux-gnu --build=x86_64-linux-gnu
--prefix=/usr --exec-prefix=/usr/lib/edgeos-frr/10.7.1
--bindir=.../bin --sbindir=.../bin --libdir=.../lib
--datarootdir=.../share --sysconfdir=.../etc
--localstatedir=/run/edgeos-frr --runstatedir=/run/edgeos-frr
--with-yangmodelsdir=.../share/yang
--enable-vtysh --enable-mgmtd --enable-user=root --enable-group=root
--disable-capabilities --disable-watchfrr --disable-doc --disable-static
--disable-snmp --disable-zeromq --disable-rpki --disable-bgp-bmp
--disable-grpc --disable-sysrepo --disable-fpm --disable-scripting
--disable-pam --disable-pcreposix --disable-protobuf --with-crypto=internal
[all non-v1 protocol daemons disabled]
```

Compiler flags are `-O2 -g` with a fixed build path.  The linker records a
content-derived SHA-1 build ID, the target `strip` removes unneeded symbols,
and the private RUNPATH is the versioned `lib` directory.  No host build
path appears in the installed RUNPATH.

## 5. Package metadata and versioning

| Field | Value |
|---|---|
| Package | `edgeos-frr-runtime` |
| Version | `10.7.1+edgeos3.0.1.e50-1` |
| Architecture | `mipsel` |
| Section / priority | `net` / `optional` |
| Depends | `libc6 (>= 2.19), libatomic1, util-linux (>= 2.29)` |
| Compression | gzip, accepted by target dpkg 1.18.25 |
| Startup | none |

The version separates upstream FRR (`10.7.1`), target/firmware suffix
(`+edgeos3.0.1.e50`) and Debian revision (`-1`).  A materially different
binary payload requires a new package version; a security update is a new
runtime build and a coordinated consumer dependency update, not an in-place
binary edit.

## 6. Installed layout and payload selection

```text
/usr/lib/edgeos-frr/10.7.1/
├── bin/{mgmtd,zebra,bgpd,staticd,vtysh,edgeos-frr-runtime-hold}
├── lib/{libfrr.so.0,libmgmt_be_nb.so.0,libyang.so.3,libjson-c.so.2,
│         libpcre2-8.so.0,libreadline.so.8,libncursesw.so.6,libtinfow.so.6}
├── share/yang/*.yang
├── share/licenses/{frr/,...}
├── share/edgeos-frr-runtime.manifest
├── share/payload.manifest
├── share/package-files.manifest
├── share/build-inputs.conf
├── share/build-sources.sha256
└── etc/frr/                 (empty, read-only defaults)
/usr/lib/edgeos-frr/current -> 10.7.1
/usr/share/doc/edgeos-frr-runtime/{copyright,README.Debian,changelog.Debian.gz,LICENSE-INVENTORY.txt,licenses}
```

`staticd` is shipped but not started by EVPN v1.  `watchfrr` and every other
FRR daemon are excluded; the consumer owns instance supervision.  No
service unit, init script, conffile, stock FRR path, global library path or
EdgeOS configuration file is installed.

## 7. Runtime-consumer contract

The manifest is data-only; consumers must not source it.  Required keys
include:

`runtime-format`, `package-version`, `frr-version`, `frr-commit`,
`patch-0001`/`patch-0002` and their digests, `build-identity`,
`architecture`, `isa`, `abi`, `float-abi`, `interpreter`,
`glibc-max-required`, `target-profile`, `runtime-prefix`,
`current-prefix`, `bin-dir`, `lib-dir`, `yang-dir`, `config-dir`,
`run-dir`, `pathspace-run-dir`, `daemons`,
`management-executables`, `daemon-executables`, `client-executables`,
`lifecycle-helper`, `run-as`, `capabilities`, `service-units`,
`auto-start`, `payload-manifest`, `payload-manifest-sha256`,
`package-files-manifest`, `supported-mode`, `no-mgmtd-fallback`,
`qualified-capabilities` and `unqualified-capabilities`.

`docs/architecture/frr-runtime-consumer-contract.md` defines discovery,
compatibility checks, executable paths, instance pathspaces, daemon start
and stop, readiness, restart behavior, privilege and lifecycle
participation.  The package does not contain EVPN-specific logic.

The consumer helper resolves and validates the runtime, creates
`/run/edgeos-frr/frr/<instance>` and `/run/edgeos-frr/lib/frr/<instance>`
with mode 0750, exports the documented environment and holds a shared lock
for the instance lifetime.  It refuses a duplicate instance, a package
transaction marker and a stale/malformed manifest.

## 8. Active-consumer lifecycle protection

The guard uses two mechanisms under `/run/edgeos-frr`:

1. `.lifecycle.lock`: a consumer holds `flock(LOCK_SH)` for its lifetime;
   package `preinst`/`prerm` take `flock(LOCK_EX|LOCK_NB)`.
2. `.lifecycle.package`: a marker written while the exclusive lock is held
   and present for the whole package transaction.  Consumer activation
   refuses while it exists.

Ordering closes the preinst-check-to-unpack gap: the marker is created
before `preinst` releases the lock, and the consumer cannot start while it
exists.  `postinst configure` and the `postrm` abort/remove paths remove the
marker only after acquiring the exclusive lock.  A failed `postinst`
deliberately leaves the marker, so consumers cannot start against a
half-configured package.

v1 refuses an active-runtime upgrade or removal; it does not replace live
daemons.  The global lock is mode 0600 in a mode-0700 run directory, so an
unprivileged local user cannot open it and block package operations.  Each
instance also holds an exclusive `<instance>.lock` (mode 0600); package
`preinst`/`prerm` refuse if any instance lock is held or any live consumer
record exists.  A killed supervisor therefore cannot silently permit a
package replacement while its child still holds the global or instance lock.

Process liveness is not reduced to `kill -0`: markers and records carry a
boot ID and `/proc/<pid>/stat` starttime, and a recycled PID with a
different identity is treated as stale.  If `/proc` is unavailable the
implementation falls back to `kill -0`, which is conservative (it may block
rather than permit an unsafe operation).

Recovery is explicit and fail-closed.  `--recover` takes the exclusive
global lock, refuses if any instance lock is held or a live consumer record
exists, and removes the package marker only after verifying the recorded
owner identity.  Stale consumer records are removed only after that check.
A `postrm purge` keeps the stable `.lifecycle.lock` inode and removes only
empty instance directories and stale records; it never unlinks the lock
while a consumer could open it.  This deliberately leaves the zero-byte
lock file after purge so a reinstall uses the same stable identity.

The package scripts are bounded, idempotent and use only target facilities:
`flock` (util-linux 2.29.2), `awk`, `mkdir`, `mv`, `rm`, `date` and `kill`.
They do not start services, touch network state or run `systemctl`.  The
consumer helper additionally verifies the installed payload manifest digest
and every listed file/symlink/directory, and in production requires
`dpkg-query` status `install ok installed`; a half-installed or corrupted
runtime is rejected before activation.

## 9. Target userspace verification

The retained firmware extraction was executed with `qemu-mipsel-static`
8.2.2 in a disposable chroot.  Findings are recorded in
[`frr-runtime-target-capabilities.md`](frr-runtime-target-capabilities.md).
The key facts are dpkg 1.18.25 (mipsel), systemd 232, bash 4.4.12 as
`/bin/sh`, dash 0.5.8, util-linux 2.29.2, libcap2-bin 2.25 and glibc
2.24-11+deb9u4.  `dpkg-deb` accepts gzip/xz/none; the package uses gzip.
`NetworkNamespacePath=` is not present in the target systemd binary;
`ip netns exec` is the documented fallback.  The chroot cannot initialize a
systemd manager, so unit parsing/execution remains an IX-C/IX-D gate.

## 10. ELF and ABI validation

`verify-runtime-package.sh` inspects every packaged ELF:

* ELF32, little-endian, MIPS R3000, o32, MIPS32r2, hard-float FPXX;
* interpreter `/lib/ld.so.1` for executables;
* `NEEDED` closure against the private library set plus the allowed
  target-provided SONAMEs;
* private RUNPATH exactly `/usr/lib/edgeos-frr/10.7.1/lib`, with no build
  or research path;
* highest required `GLIBC_*` symbol version at most 2.19 against the target
  2.24;
* no unexpected non-ELF file or path outside the private prefix and package
  docs;
* root ownership, no setuid/setgid/world-writable entries and no conffiles;
* package metadata and maintainer-script syntax.

The independent verifier passed on the built package: every packaged ELF is
ELF32 LSB MIPS R3000, o32, MIPS32r2, hard-float FPXX, with interpreter
`/lib/ld.so.1`; every `NEEDED` entry resolves to the private library set or
the allowed target-provided SONAMEs; every executable/library RUNPATH is
exactly `/usr/lib/edgeos-frr/10.7.1/lib`; the highest required `GLIBC_*`
symbol version is **2.19** (target 2.24); no non-private path, conffile,
setuid/setgid or world-writable entry was found.  The package rejects any
path outside `/usr/lib/edgeos-frr/<version>` and
`/usr/share/doc/edgeos-frr-runtime`.  The verifier report is retained as
sanitized evidence; the raw package is outside Git.

## 11. Package-installed runtime qualification

The qualification uses the actual `.deb`, installs it with the target
dpkg into a copy of the retained rootfs and executes the packaged MIPS
binaries through qemu in an isolated IPv6 namespace with an independent
GoBGP 3.37.0 peer.

The package-installed MIPS runtime was exercised in an isolated IPv6
namespace with GoBGP 3.37.0:

| Check | Result |
|---|---|
| Target dpkg install and packaged executables | PASS |
| mgmtd initialization, VTY/backend sockets | PASS |
| vtysh to the private pathspace | PASS |
| zebra initialization, `zserv.api`, mgmtd backend registration | PASS |
| IPv6 BGP session with the independent GoBGP peer | PASS |
| EVPN type 3 IMET received | PASS |
| EVPN type 2 MAC/IP received | PASS |
| EVPN withdrawal and re-advertisement | PASS |
| zebra/mgmtd restart | PASS for socket recreation; re-registration observed before the qemu netlink overrun |
| No SIGBUS, no persistent NB_OP_CHANGE storm, bounded BE-client errors | PASS for the mgmtd-running phase; the no-mgmtd workaround is not a supported configuration (see below) |

The record in `docs/research/evidence/frr-runtime/runtime-qualification.txt`
covers one run with two distinct phases.  In the coherent phase zebra
registers as mgmtd backend client 1, then exits on the known qemu-user
`netlink-dp-in recvmsg overrun: Invalid argument`; FRR treats that error as
unrecoverable.  This is a qemu-user netlink limitation, not evidence of an
ER-X kernel defect, and the checks that need a live zebra are recorded as
skips.  The run then continues on the no-mgmtd diagnostic baseline for
BGP/EVPN route exchange; that phase is a test workaround, not a supported
runtime mode, and it triggers the known BE-client/NB_OP_CHANGE retry
behavior when the backend is stopped.  The two phases are not combined into
a claim of complete coherent packaged-runtime qualification.
EVPN type 2 MAC-only could not be originated by the GoBGP CLI (it requires
a MAC and an IP); the retained native-FRR research evidence covers MAC-only
origination.  These are recorded limitations, not passes.

The manifest's `qualified-capabilities` value is the package capability
inventory, not a fresh physical qualification.  It lists only
`mgmtd-frontend`, `zebra-zapi`, `zebra-backend-registration`,
`bgp-l2vpn-evpn-session`, `evpn-type-2-mac-ip`, `evpn-type-3`,
`vtysh-management` and `alignment-regression`.  `zebra-evpn-fdb-package-level`,
`bgp-ipv6-unicast-route-exchange`, `evpn-type-2-mac-only`, L3VNI/IRB/type 5,
multihoming, offload and MAC Mobility sequence processing are in
`unqualified-capabilities`; FDB programming and forwarding remain IX-D
gates.  The manifest also records `supported-mode=coherent-mgmtd` and
`no-mgmtd-fallback=forbidden`; the no-mgmtd execution used only as a QEMU
workaround is not a supported consumer mode.

The alignment regression from patch 0002 is executed against the packaged
`libfrr`; the test covers aligned and misaligned append points, every
alignment residue class, byte-exact framing, queued streams, rotation and
message counters.

The retained `tests/lib/test_mgmt_msg` binary (the `.libs` ELF, not the
libtool wrapper) was copied into the target rootfs and executed against the
packaged `libfrr`.  It printed `mgmt_msg tests passed` and exited 0.  The
test covers naturally aligned and misaligned append points, every alignment
residue class, byte-exact framing, multiple queued messages, stream
rotation and message counters.  The unpatched negative control remains the
retained research record; no unpatched library is distributed.

QEMU limitations that remain: the research record's VXLAN/FDB dataplane
limitation (`netlink-dp-in recvmsg overrun`, generic-netlink
`EOPNOTSUPP`) is a qemu-user limitation, not an ER-X kernel defect.  This
phase does not claim VXLAN forwarding, FDB programming or target-kernel
behavior.

## 12. Reproducibility

Three independent clean builds were run from the pinned build tree:
build A with `TZ=UTC`, `LC_ALL=C`, umask 0022, and build B with
`TZ=America/New_York`, `LC_ALL=C.UTF-8`, umask 0077, in different output
paths and at different times, both from
`efa402aa2f806b82663bfa41d7a12522a5f2007a`; build C repeated build A's
host context from the final branch head
`0ef5ba6d52775c474e3fb373b228d24554aea67d`, whose later commits touch
only tests and documentation.  **The complete `.deb` is byte-identical
across all three builds** (SHA-256
`a88bc35189b5f34be7ce7028bcafa76e67297b0de0068b92fb2adafb8ab6d1de`), and
the runtime, payload and package-files manifests, build provenance and
license inventory are identical.  All payload member hashes match.  No
compiled output was reused between builds.

The package-affecting inputs are identical in all three source revisions;
the post-build test/documentation commits demonstrably do not change the
payload.  The `gzip -n` archive ordering and the fixed
`SOURCE_DATE_EPOCH` make the `.deb` independent of host timezone, locale
and umask.

The canonical corresponding-source artifact is generated by build C from
the final branch head and is
`42edb4b99a568d3c65e2647ebf2e698a80b12f0744cdd603d86d8e5155fca0d9`
(113,377,213 bytes).  `build/frr-runtime/verify-source-archive.sh` checks
the finished package/corresponding-source pair without rebuilding.

The comparison covers the complete `.deb`, the extracted file manifests,
individual member hashes, the runtime/payload/package manifests, the build
provenance and the corresponding-source archive.  `SOURCE_DATE_EPOCH` is
1795996800 (2026-11-30T00:00:00Z), derived from `debian/changelog`.
Build paths are fixed as `/build` and `/src`; locale, timezone and umask
are controlled; archive member order is sorted; gzip headers are
normalized; the target `strip` is used.

## 13. Installation, upgrade, removal and coexistence

The target-compatible lifecycle suite passed **55/55** checks using the
real target dpkg 1.18.25 and the package maintainer scripts:

* clean installation, reinstallation and file/ownership checks;
* stock `/usr/bin/vtysh`, `/usr/sbin/bgpd`, `Vyatta::Interface.pm` and
  `/config/config.boot` unchanged; `/usr/lib/frr`, `/etc/frr` and
  `/usr/lib/mipsel-linux-gnu/libfrr.so.0` absent;
* active-consumer removal refused; the refused prerm leaves dpkg's desired
  state as `deinstall ok installed` but keeps the payload; after the
  consumer stops, removal and purge complete;
* active-consumer upgrade refused; the original version remains;
* inactive upgrade, removal and purge;
* exact-dependency removal refusal with a dependent test package;
* unpack-only installation leaves the marker; the consumer refuses;`
  `dpkg --configure -a` repairs it and the consumer starts;
* stale marker rejection and explicit `--recover`;
* no service or daemon starts during installation.

The four-package transaction, hardware install and boot remain IX-D
gates.

The target lifecycle suite uses the real dpkg 1.18.25 and the package's
maintainer scripts.  It covers clean installation, reinstallation,
inactive-runtime upgrade, removal, purge, refused active removal, refused
active upgrade, an unpack/configure split and stale-marker recovery.  A
dependent test package proves exact-dependency removal refusal.  Stock
`/usr/bin/vtysh`, `/usr/sbin/bgpd`, `/opt/vyatta/.../Interface.pm`,
`/config/config.boot` and absent `/usr/lib/frr`, `/etc/frr` and
`/usr/lib/mipsel-linux-gnu/libfrr.so.0` are compared before and after
installation/removal.  The four-package transaction, physical install and
edgeos-vxlan coexistence on hardware remain IX-D gates; the static VXLAN
suite is unaffected.

## 14. Privilege model and instance isolation

The qualified baseline is root inside the consumer's network namespace,
matching the physically qualified research runtime.  The package does not
create a user, set file capabilities, setuid bits or sudo access.  A
dedicated-user/capability variant was evaluated only to the extent recorded
below; if not qualified for zebra netlink/FDB operation, it is not adopted.

The package does not create a `frr` user or grant file capabilities.  The
target has `setcap`/`getcap`/`capsh` and systemd capability directives, but
a dedicated-user/capability **build** was not completed in this phase; it
requires a libcap cross-build, a separate full FRR build and re-qualified
zebra netlink/FDB operation.  That is an explicit IX-D gate, not a silent
adoption.  The root-in-namespace baseline and its limitations are stated in
the package README and the consumer contract.

Instance isolation uses FRR pathspaces (`-N <instance>`) and a private
`/run/edgeos-frr/frr/<instance>` directory; the consumer generates configs
under its own `/run` tree and starts each daemon with `-P 0` to disable
TCP VTY.  The qualification verifies that vtysh connects only to the
selected pathspace and that mgmtd/zebra/bgpd use the private sockets.
Filesystem and socket isolation is not a security sandbox.

## 15. Corresponding source and licensing

The corresponding-source environment is generated by
`build/frr-runtime/make-source-archive.sh`; it contains the pinned FRR and
dependency archives, the Debian build-tool packages, the product build
scripts and the two patches.  It is reproducible (sorted members, fixed
ownership/mtimes, `gzip -n`) and is not committed to Git.  The package ships
the full FRR `doc/licenses/` set, the readline GPL-3.0 text, and the
libyang/json-c/pcre2/ncurses texts; `debian/copyright` is component-scoped.
`vtysh` is described as a GPL-3.0-or-later combined work with readline; the
rest of FRR remains GPL-2.0-or-later.  Legal review before publication is
still required.

`build/frr-runtime/verify-source-archive.sh` cross-checks the finished pair
without rebuilding: it verifies the archive's member manifest, the package's
embedded build-input and source-digest copies, every pinned component
archive, both patches and the package manifest patch identities, the
installed license material and the absence of a virtual ABI declaration.
It is engineering verification, not a legal review.

The source archive contains the pinned FRR and dependency sources, the two
patches, the build tools, the product build scripts and the package
metadata.  It is generated outside Git.  The package ships component license
texts under `share/licenses/` and a machine-readable inventory.  The FRR
`COPYING` notice is not a full GPL text; the full `doc/licenses/GPL-2.0`
is included.  `vtysh` is a GPL-3.0-or-later combined work with readline;
the rest of FRR remains GPL-2.0-or-later.  No blanket license is assigned
to the composite binary distribution.  Legal review before publication is
still required.

## 16. Storage and resource envelope

The built package is 5,051,256 bytes compressed and reports
`Installed-Size: 17,632 KiB`; the payload manifest and package-file
manifest are inside the package.  The canonical corresponding-source
archive is 113,377,213 bytes.  The corresponding-source archive is
larger than the binary package and is generated outside Git.  The target
NAND has no room for two runtime copies or unbounded logs; IX-D must
measure physical NAND/RAM/CPU and confirm the one-version, volatile-log
design.

QEMU host RSS is not ER-X memory.  No hard aggregate containment is
claimed; the target kernel exposes no cgroup memory controller.  IX-D must
measure physical RSS/PSS, NAND, CPU and log growth.

## 17. Security and maintenance

The runtime includes FRR 10.7.1 and the dependency versions pinned in
`inputs.conf` (libyang 3.13.6, json-c 0.12.1, pcre2 10.42, readline 8.2,
ncurses 6.4) plus target glibc 2.24.  These are compatibility choices, not
a modern security baseline.  No claim is made that the dependency set has
no known vulnerabilities; a release-time vulnerability review and a new
runtime build are required for any security update.  Private paths and the
network namespace are not a security sandbox.  A dedicated-user/capability
model remains unqualified.  This is a release-review input, not a release
approval.

The runtime is private-path-isolated, not sandboxed.  Underlay BGP/VXLAN
listeners remain reachable on the underlay segment if the consumer exposes
them; EdgeOS firewall coverage is path-dependent (the ADR records this).
Dependency security updates require a new runtime build, source/license
review and coordinated consumer version pin.  The historical glibc/GCC
baseline is a compatibility choice, not a long-term security baseline.

## 18. Regression results

`bash test/run.sh` passes **574 checks** (11 build + 64 helper + 122
firewall + 93 templates + 70 mock + 16 qualification-evidence contract +
71 FRR runtime contract + 127 EVPN).  The static VXLAN source, templates, installer,
package payload and dependency lines are unchanged.  A canonical static
build from `origin/main` and from the branch build tree produced
byte-identical packages: `edgeos-vxlan`
`448902a9ce9d8aca30f6fb1d0a013eef42801d69d3c417b73515ee4ad0f78662` and
`edgeos-vxlan-kmod`
`bf030dccd950d28aa97e7363707652986328a88b6e9108ca7cf584a7ba729bb4`.
The privileged dual-stack and IPv6-only namespace suites were not re-run
in this phase; their existing records remain the current evidence for
those paths.

The existing static VXLAN packages, installer and templates are unchanged.
The new off-device suite is part of `test/run.sh`; the static and dual-stack
coverage is not weakened.  The privileged namespace suites were not
re-run in this phase unless recorded below.

## 18.1 Local test entry points

```sh
# Off-device repository suite (574 checks; no root, no target rootfs).
bash test/run.sh

# Target-compatible package lifecycle (real target dpkg 1.18.25, qemu).
test/frr-runtime-package.sh \
    --package <built.deb> \
    --target-root <retained-EdgeOS-rootfs> \
    --qemu <qemu-mipsel-static> \
    --source-cache <pinned-source-cache> \
    --evidence-dir <empty-evidence-dir>

# Package-installed MIPS control-plane qualification (privileged container).
test/frr-runtime-qualify.sh \
    --package <built.deb> \
    --target-root <retained-EdgeOS-rootfs> \
    --qemu <qemu-mipsel-static> \
    --gobgp-dir <gobgpd-gobgp-directory> \
    --source-cache <pinned-source-cache> \
    --evidence-dir <empty-evidence-dir>
```

The target rootfs and source cache are read-only inputs.  The wrappers copy
the rootfs inside a disposable privileged container; the retained tree is
not modified.  Evidence directories must be empty or absent.

## 19. Remaining physical qualification gates (IX-D)

1. Install, upgrade, downgrade, remove and reboot the four-package set on an
   authorized ER-X; verify boot and configuration persistence.
2. Qualify the root-in-namespace baseline or the dedicated-user/capability
   variant for zebra netlink/FDB operations.
3. Measure native RSS/PSS, `MemAvailable`, NAND, CPU and log growth; verify
   the provisional guard thresholds.
4. Verify systemd unit parsing/execution, namespace entry and journald
   behavior on the vendor systemd 232.
5. Exercise target-kernel VXLAN/bridge/FDB programming and tenant
   forwarding with the package-installed runtime; distinguish qemu limits.
6. Run the four-package failed-transaction and dependency-removal matrix on
   the target.
7. Characterize EdgeOS firewall/HNAT coverage for namespace traffic.
8. Record a new dated hardware qualification; do not rewrite this record.

## 20. IX-C handoff

The consumer contract and the minimal helper example are in
[`frr-runtime-consumer-contract.md`](frr-runtime-consumer-contract.md).
The next application must:

* depend on the exact runtime version;
* resolve `current`, verify the manifest and pin the version/profile;
* use the manifest paths, not hard-coded build paths;
* generate configs under its own `/run` tree and pass explicit `-f`;
* select one pathspace per instance and start mgmtd before zebra/bgpd;
* pass `-P 0` to every daemon and use `vtysh -N <instance>`;
* run the instance under `edgeos-frr-runtime-hold` and keep it alive;
* treat daemon exit as failure and implement bounded restart;
* fail closed on runtime/version/manifest/lifecycle mismatch;
* leave the IX-C EdgeOS tenant-bridge veth-preservation gate unresolved
  until its own test passes.

## 21. Limitations

* No physical ER-X execution; no `H` claim.
* No target-kernel VXLAN/FDB/forwarding qualification.
* No four-package transaction or boot qualification.
* Systemd unit execution and journald behavior are not exercised.
* Dedicated-user/capability variant is not physically qualified.
* The runtime is not a security sandbox; the namespace isolates forwarding
  state, not credentials or filesystem access.
* MAC Mobility sequence processing and competing-advertisement resolution
  remain unqualified; this package adds no knob.
* The historical toolchain and glibc are compatibility choices, not a
  modern security baseline.
* The package is not published, tagged or merged.

## 22. Deliverables and identity

| Item | Value |
|---|---|
| Package | `edgeos-frr-runtime_10.7.1+edgeos3.0.1.e50-1_mipsel.deb` |
| Package SHA-256 | `a88bc35189b5f34be7ce7028bcafa76e67297b0de0068b92fb2adafb8ab6d1de` |
| Package size | 5,051,256 bytes |
| Installed size | 17,632 KiB |
| Payload manifest SHA-256 | `fb260a8ee0adc4c370cf977a41e9b4765da16c7216e13c8538692afd015a6f7b` |
| Build identity | `sha256:0bfc9d170bff16a03bf07a707c6042515f520d6229dc62969e2a46990234b486` |
| Corresponding-source SHA-256 | `42edb4b99a568d3c65e2647ebf2e698a80b12f0744cdd603d86d8e5155fca0d9` (113,377,213 bytes) |
| Source commit | `0ef5ba6d52775c474e3fb373b228d24554aea67d` (final branch head; builds A/B ran from its ancestor `efa402a`) |
| Branch HEAD | `0ef5ba6d52775c474e3fb373b228d24554aea67d` at qualification time; the delivery report records the final head. |
| Working tree | Clean tracked tree; `crane.txt` remains untracked and preserved. |

The artifact and build evidence are outside Git under the documented
artifact directory; the repository retains the build inputs, tests,
manifests and a sanitized evidence summary.
