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
| Provides | `edgeos-frr-runtime-abi-10.7 (= 10.7.1)` |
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
`package-files-manifest`, `qualified-capabilities` and
`unqualified-capabilities`.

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
daemons.  A stale marker left by an interrupted operation is fail-closed.
`edgeos-frr-runtime-hold --recover` takes the exclusive lock, verifies the
marker owner's PID is gone and removes the marker.  Recovery is explicit,
not automatic.

The package scripts are bounded, idempotent and use only target facilities:
`flock` (util-linux 2.29.2), `awk`, `mkdir`, `mv`, `rm`, `date` and `kill`.
They do not start services, touch network state or run `systemctl`.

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

<!-- RESULT:ELF -->

## 11. Package-installed runtime qualification

The qualification uses the actual `.deb`, installs it with the target
dpkg into a copy of the retained rootfs and executes the packaged MIPS
binaries through qemu in an isolated IPv6 namespace with an independent
GoBGP 3.37.0 peer.

<!-- RESULT:RUNTIME -->

The alignment regression from patch 0002 is executed against the packaged
`libfrr`; the test covers aligned and misaligned append points, every
alignment residue class, byte-exact framing, queued streams, rotation and
message counters.

<!-- RESULT:ALIGNMENT -->

QEMU limitations that remain: the research record's VXLAN/FDB dataplane
limitation (`netlink-dp-in recvmsg overrun`, generic-netlink
`EOPNOTSUPP`) is a qemu-user limitation, not an ER-X kernel defect.  This
phase does not claim VXLAN forwarding, FDB programming or target-kernel
behavior.

## 12. Reproducibility

<!-- RESULT:REPRO -->

The comparison covers the complete `.deb`, the extracted file manifests,
individual member hashes, the runtime/payload/package manifests, the build
provenance and the corresponding-source archive.  `SOURCE_DATE_EPOCH` is
1795996800 (2026-11-30T00:00:00Z), derived from `debian/changelog`.
Build paths are fixed as `/build` and `/src`; locale, timezone and umask
are controlled; archive member order is sorted; gzip headers are
normalized; the target `strip` is used.

## 13. Installation, upgrade, removal and coexistence

<!-- RESULT:LIFECYCLE -->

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

<!-- RESULT:PRIVILEGE -->

Instance isolation uses FRR pathspaces (`-N <instance>`) and a private
`/run/edgeos-frr/frr/<instance>` directory; the consumer generates configs
under its own `/run` tree and starts each daemon with `-P 0` to disable
TCP VTY.  The qualification verifies that vtysh connects only to the
selected pathspace and that mgmtd/zebra/bgpd use the private sockets.
Filesystem and socket isolation is not a security sandbox.

## 15. Corresponding source and licensing

<!-- RESULT:LICENSE -->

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

<!-- RESULT:STORAGE -->

QEMU host RSS is not ER-X memory.  No hard aggregate containment is
claimed; the target kernel exposes no cgroup memory controller.  IX-D must
measure physical RSS/PSS, NAND, CPU and log growth.

## 17. Security and maintenance

<!-- RESULT:SECURITY -->

The runtime is private-path-isolated, not sandboxed.  Underlay BGP/VXLAN
listeners remain reachable on the underlay segment if the consumer exposes
them; EdgeOS firewall coverage is path-dependent (the ADR records this).
Dependency security updates require a new runtime build, source/license
review and coordinated consumer version pin.  The historical glibc/GCC
baseline is a compatibility choice, not a long-term security baseline.

## 18. Regression results

<!-- RESULT:REGRESSION -->

The existing static VXLAN packages, installer and templates are unchanged.
The new off-device suite is part of `test/run.sh`; the static and dual-stack
coverage is not weakened.  The privileged namespace suites were not
re-run in this phase unless recorded below.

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
| Package SHA-256 | TBD |
| Package size | TBD |
| Installed size | TBD |
| Payload manifest SHA-256 | TBD |
| Build identity | TBD |
| Corresponding-source SHA-256 | TBD |
| Source commit | TBD |
| Branch HEAD | TBD |
| Working tree | TBD |

The artifact and build evidence are outside Git under the documented
artifact directory; the repository retains the build inputs, tests,
manifests and a sanitized evidence summary.
