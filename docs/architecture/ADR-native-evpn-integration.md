# ADR — native EVPN integration and modular product architecture

**Status:** proposed architecture, Phase IX-A, 2026-11-30.
**Decision owner:** maintainer review required before implementation.
**Repository base:** `origin/main`
`7265dbf9621c545bd143acc40c58087698f3f51f` (2026-11-30 08:37:38 -0500, merge of PR #21).
**Design branch:** `design/native-evpn-integration`.
**Scope:** architecture, package boundaries, configuration schema, lifecycle and implementation
roadmap. No product code, package, installer, CI, release, kernel or upstream-FRR change is made by
this record. No physical router access was used.
**Evidence convention:** `I` implementation/source, `A` automated off-device, `S` simulated
EdgeOS, `N`/`N6`/`N6-R`/`N6-R-P` Linux namespace, `H` physical ER-X, `L` inferred, `—` not
exercised. The full class definitions are in `AGENTS.md` and `docs/README.md`; a research result is
not a product qualification.

## 1. Decision summary

Adopt an optional EVPN product in the existing repository, built from four Debian packages:

| Package | Architecture | Role |
|---|---|---|
| `edgeos-vxlan-kmod` | `mipsel` | Existing kernel-module payload; unchanged boundary. |
| `edgeos-vxlan` | `all` | Existing static VXLAN integration; unchanged behaviour, independently installable. |
| `edgeos-frr-runtime` | `mipsel` | Private, versioned FRR 10.7.1 runtime; no services, no configuration, no network state on install. |
| `edgeos-evpn` | `all` | Optional EVPN configuration, reconciliation and service lifecycle; depends on the other two. |

The EVPN dataplane is the already-qualified FRR/Zebra architecture, placed inside a dedicated Linux
network namespace. EdgeOS continues to own the default namespace, its routing stack, its bridges,
its firewall and its configuration engine. FRR owns EVPN/BGP state and remote FDB state **only
inside its namespace**. The existing static VXLAN reconciler is not modified and cannot see, delete
or flush EVPN state.

The namespace is a forwarding-state ownership boundary, **not** a process/filesystem security
sandbox. Privilege separation is a separate, unqualified gate (§6.4, §7.6).

Version one is deliberately narrow:

* IPv6 underlay, IPv6 VTEP addresses and IPv6 BGP transport;
* traditional one-VXLAN-device-per-VNI with one Linux bridge per VNI;
* EVPN type 2 (MAC/IP) and type 3 (IMET), head-end replication and multiple remote VTEPs;
* L2 extension only — tenant Layer 3 remains on the EdgeOS bridge;
* native EdgeOS configuration, operational status commands, explicit lifecycle, persistence and
  restart recovery.

It is not an L3VNI, IRB, type 5, EVPN multihoming, single-VXLAN-device, hardware-offload or
IPv4-EVPN claim. Complete MAC Mobility sequence processing and competing-advertisement resolution
are **unqualified**, not intentionally disabled: v1 preserves native FRR behavior and adds no MAC
Mobility knob. L3VNI, IRB, type 5, EVPN multihoming, single-VXLAN-device, hardware offload and IPv4
EVPN remain unimplemented; complete MAC Mobility sequence processing remains unqualified.

The decision is recorded as a set of alternatives and gates in §12. The implementation roadmap is
§11. The configuration schema and examples are in
[`evpn-configuration-model.md`](evpn-configuration-model.md); the state machine, failure handling and
security/resource model are in [`evpn-lifecycle.md`](evpn-lifecycle.md).

## 2. Current implementation inventory

The inventory is the actual repository at the base commit, not a proposed design.

### 2.1 Packages and payload

| Component | Current files | Current behaviour | Relevance to EVPN |
|---|---|---|---|
| Kernel module package | `debian/control` (`edgeos-vxlan-kmod`), `debian/edgeos-vxlan-kmod.*`, `modules/4.14.54-UBNT/vxlan.ko`, `modules/4.14.54-UBNT/udp_tunnel.ko`, `patches/4.14.54-UBNT/CVE-2022-50405.patch` | Installs `vxlan.ko` at `/lib/modules/4.14.54-UBNT/extra/` and a CVE-2022-50405 backport of `udp_tunnel.ko`; diverts the vendor `udp_tunnel.ko`; runs `depmod` and loads `udp_tunnel`, `ip6_udp_tunnel`, `vxlan`; refuses removal while live VXLAN interfaces exist. | Reused unchanged. EVPN needs the same module pair. |
| Static VXLAN integration | `debian/edgeos-vxlan.install`, `templates/interfaces/vxlan/**`, `src/vyatta-vxlan`, `src/vyatta-vxlan-addr`, `src/vyatta-vxlan-bridge`, `src/vyatta-vxlan-firewall`, `src/Interface.pm` | Native `interfaces vxlan vxlanN`; fixed-remote point-to-point VXLAN; dual-family underlay; family-aware MTU; addresses; bridge membership; native firewall attachments; recreation with live-state rollback; deterministic MACs; boot restoration. | Reused unchanged for static users; its address helper is a shared dependency. Its reconciler must remain isolated from EVPN. |
| EdgeOS interface recognition | `src/Interface.pm`, `upstream/libvyatta-cfg1/Interface.pm`, `debian/edgeos-vxlan.preinst`, `debian/edgeos-vxlan.postrm` | Diverts the stock `/opt/vyatta/share/perl5/Vyatta/Interface.pm` (hash-checked) and adds `'^vxlan[\d]+$' => { path => 'vxlan' }`. | The same mechanism pattern is available for future products, but EVPN v1 does not require another diverted file. |
| Installer | `install.sh` | Pins v0.3.0 kernel and integration packages with SHA-256; checks firmware/kernel; installs both in one `dpkg` transaction. | Static path must remain unchanged. EVPN needs a separate, pinned profile in IX-E. |
| Reproducible build | `scripts/build-reproducible.sh`, `scripts/verify-reproducible-build.sh`, `containers/reproducible-build/`, `debian/changelog` | Materialises `git archive`, normalises mtimes to `SOURCE_DATE_EPOCH`, builds the two current packages, compares independent builds. | The pattern is reusable for new packages, but the trusted release lifecycle and `ci.yml`/`release.yml` must not be changed in this assignment. |
| Validation | `test/run.sh`, `test/unit-*.sh`, `test/mock.sh`, `test/integration-netns.sh`, `test/ipv6-only-netns.sh` | 376-check off-device baseline (11 build + 64 helper + 122 firewall + 93 templates + 70 mock + 16 qualification-evidence contract), plus privileged namespace suites. | EVPN must add its own tests without weakening or replacing static/dual-stack coverage. |

The tracked working tree at the design base is clean; `crane.txt` is untracked and is preserved.
Unrelated host `edgeos-ipv6-sadr` work and its namespaces are outside this change; no host namespace,
interface or router is touched. The current package version in `debian/changelog` is the unreleased
`0.3.1+edgeos3.0.1.e50`; the EVPN product version is proposed in §9, not assigned here.

### 2.2 Existing ownership boundaries

The static product already establishes the ownership style the EVPN product must follow:

* **EdgeOS owns** `/config/config.boot`, the configuration engine, the default namespace, NSM/RIBD/
  IMI, physical interfaces, native bridges, routing and firewall.
* **`edgeos-vxlan` owns** only the `vxlanN` netdevices derived from `interfaces vxlan`, their
  addresses, bridge membership and native firewall attachments. It does not delete other
  interfaces, flush global FDB state or replace the routing stack.
* **`edgeos-vxlan-kmod` owns** the kernel-module files and the vendor `udp_tunnel.ko` divert.
* **Fail-closed live-state capture** precedes destructive static-VXLAN operations; if the previous
  state cannot be captured completely, the commit is refused.
* **EdgeOS commits are not atomic.** A failed commit can leave a partially applied subtree; the
  documented rule is not to `save` until configuration and kernel state agree again.

The EVPN design keeps those boundaries and adds a namespace boundary rather than extending the
static reconciler's default-namespace ownership.

### 2.3 Research evidence that the design depends on

| Evidence | Record | What it establishes | What it does not establish |
|---|---|---|---|
| Target-kernel VXLAN/bridge/FDB primitives | [`../research/evpn-kernel-capabilities.md`](../research/evpn-kernel-capabilities.md) | `I`: Linux 4.14.54-UBNT supports no-remote IPv6 VXLAN, IPv6 FDB destinations, multiple all-zero replication destinations, `NTF_EXT_LEARNED`, independent learning controls. `N6`: a three-VTEP contemporary-Linux fabric forwards traffic. | Target-kernel execution or hardware forwarding. |
| MIPS FRR build and protocol operation | [`../research/frr-mips-feasibility.md`](../research/frr-mips-feasibility.md), [`../research/frr-mips-mgmtd-followup.md`](../research/frr-mips-mgmtd-followup.md) | `I`/`A`/`N6`: FRR 10.7.1 cross-builds for the EdgeOS o32/MIPS32r2/FPXX ABI, loads through the target loader/libc, exchanges IPv6 BGP and EVPN type 2/3 routes, and receives independent GoBGP routes. | ER-X target-kernel execution, VNI import or forwarding at that phase. |
| MGMTd stabilization and physical EVPN | [`../research/frr-mips-stabilization.md`](../research/frr-mips-stabilization.md) | `H`: the `mgmt_msg_hdr` alignment correction is retained as two upstream-format patches; a coherent mgmtd+zebra+bgpd build runs on the ER-X; IPv6 BGP EVPN, vendor-kernel FDB programming, tenant forwarding and multi-VTEP operation work in an isolated namespace; a two-hour run is recorded. | A product package, EdgeOS reconciler, ownership boundary, production stability, or complete MAC Mobility sequence processing/competing-advertisement resolution. |
| Physical EVPN baseline | [`../research/evpn-physical-erx.md`](../research/evpn-physical-erx.md) | `H`: one physical ER-X, one reference VTEP, one L2VNI, namespace-scoped, type 2/3 and FDB programming. | Product integration, cross-implementation, long-duration or production coexistence. |
| Forwarding performance | [`../research/mt7621-software-forwarding-optimization.md`](../research/mt7621-software-forwarding-optimization.md), [`../research/mt7621-forwarding-performance-final-review.md`](../research/mt7621-forwarding-performance-final-review.md) | Software VXLAN forwarding is the path; no runtime tuning candidate was adopted; EVPN single-flow TCP was 233–248 Mbps in the tested research topology. | An EVPN product performance guarantee or hardware VXLAN offload. |
| Phase VIII-B authorization correction | [`../research/mt7621-software-forwarding-optimization.md`](../research/mt7621-software-forwarding-optimization.md) §6, `test/unit-p8b-auth.sh` | `A`: a generation-bound mutation authorization gate with lock, absolute deadline, live-watchdog check and post-restore revocation. | Physical qualification of the corrected gate. |

The dominant lesson from Phase VIII-B is architectural, not performance-related: **mutation authority
must be enforced at the mutation entry point**, not inferred from process state, a marker file or a
successful restore. The EVPN lifecycle adopts that principle in §4 of
[`evpn-lifecycle.md`](evpn-lifecycle.md).

## 3. Package boundary decision

### 3.1 Four packages, one repository

The repository name and the existing static product are preserved. The kernel-module packaging
boundary is preserved. No additional repository is created and no upstream FRR tree is vendored into
Git.

| Package | Must be independently installable | Must not depend on | Starts services on install |
|---|---|---|---|
| `edgeos-vxlan-kmod` | Yes | FRR, EVPN | No; loads modules only |
| `edgeos-vxlan` | Yes, without FRR | FRR, EVPN | No |
| `edgeos-frr-runtime` | Yes, alone | VXLAN, EVPN, EdgeOS config | **No** |
| `edgeos-evpn` | No; requires both | — | No; installation does not enable an instance |

This satisfies the assignment's independence rules:

* static VXLAN remains backward compatible and does not acquire an FRR dependency;
* installing the runtime alone places binaries and libraries but starts no routing daemon;
* installing EVPN does not activate an unconfigured EVPN instance;
* removing EVPN leaves static VXLAN and the runtime in place (the runtime becomes removable when no
  dependent package remains);
* removing the runtime is refused by Debian while `edgeos-evpn` is installed;
* upgrades do not change configured service intent.

The existing `edgeos-vxlan` dependency line and the static `install.sh` semantics are frozen for
IX-A/IX-B: no FRR/EVPN dependency is added to the static package, and the EVPN package is additive.
The exact dependency and installer contract is recorded in §9.1.

### 3.2 Shared code: no extraction now

The static package contains reusable address validation and canonicalisation
(`vyatta-vxlan-addr`), the EdgeOS interface-recognition change and bridge/firewall lifecycle helpers.
The EVPN reconciler needs address validation and canonicalisation, but not the static reconciler's
default-namespace creation or firewall logic.

**Decision:** keep shared address validation in `edgeos-vxlan` for the first EVPN release and let
`edgeos-evpn` depend on the exact compatible `edgeos-vxlan` version. Do **not** create a new
`edgeos-net-common` package or a new shared library now. Extract code only when a second independent
consumer or a demonstrably incompatible release cadence exists. EVPN-specific validation
(prefix-length rules, RD/RT syntax, router-ID semantics, VNI/bridge naming) belongs in an EVPN helper,
not in the static VXLAN package.

Rationale: the current shared surface is small, the dependency direction is already required, and a
new package would add install-order, versioning and ownership complexity without removing a real
coupling. The static reconciler and the EVPN reconciler must not call each other's lifecycle logic.

### 3.3 Why EVPN is not merged into `edgeos-vxlan`

* Static users must be able to upgrade VXLAN without a private FRR runtime or a new service.
* The runtime is potentially reusable by future routing applications; it must not be hidden inside
  the static VXLAN package.
* The EVPN package needs a different lifecycle, namespace, configuration tree and testing surface.
* A single package would make the FRR runtime's GPL/source obligations and the static package's
  existing qualifications harder to keep separate.

## 4. Dependency graph

```text
                        +---------------------------+
                        |  edgeos-vxlan-kmod        |
                        |  mipsel; modules + divert |
                        +-------------+-------------+
                                      ^
                                      | exact binary version
                        +-------------+-------------+
                        |  edgeos-vxlan             |
                        |  all; static VXLAN        |
                        |  templates + reconciler   |
                        +-------------+-------------+
                                      ^
                                      | exact product version
                        +-------------+-------------+
                        |  edgeos-evpn              |
                        |  all; EVPN templates,     |
                        |  reconciler, units        |
                        +-------------+-------------+
                                      |
                                      | exact FRR runtime version
                                      v
                        +---------------------------+
                        |  edgeos-frr-runtime       |
                        |  mipsel; private FRR      |
                        |  binaries, libs, YANG     |
                        +---------------------------+
```

Static users stop at `edgeos-vxlan`; they do not install `edgeos-evpn` or the runtime.

Dependency rules:

* `edgeos-vxlan` depends on `edgeos-vxlan-kmod (= ${binary:Version})` and the tested EdgeOS packages,
  as it does today.
* `edgeos-evpn` depends on `edgeos-vxlan (= ${binary:Version})` and
  `edgeos-frr-runtime (= <qualified-FRR-version>)`, plus the stock EdgeOS configuration packages it
  needs. The exact pins are intentional for the first coordinated release.
* `edgeos-frr-runtime` depends only on target runtime libraries (`libc6`, `libgcc1`, `libatomic1` and
  equivalents); it does not depend on `edgeos-vxlan`, `edgeos-evpn`, `vyatta-cfg-system` or an
  EdgeOS service.
* No package depends "upwards" on `edgeos-evpn`. The static and runtime packages cannot be broken by
  an EVPN removal.
* A future ABI virtual package (for example `edgeos-frr-runtime-abi-10.7`) can relax the exact FRR
  pin once a second consumer exists. It is not introduced now.

## 5. File and resource ownership matrix

### 5.1 Files and configuration

| Resource | Owner | Location | Persistent | Rules |
|---|---|---|---|---|
| Kernel modules | `edgeos-vxlan-kmod` | `/lib/modules/4.14.54-UBNT/extra/vxlan.ko`; `/lib/modules/4.14.54-UBNT/kernel/net/ipv4/udp_tunnel.ko` | Yes (package files) | Vendor `udp_tunnel.ko` preserved by `dpkg-divert` as `.edgeos-vxlan-stock`; never overwrite an unexpected vendor file. |
| Static VXLAN helpers | `edgeos-vxlan` | `/opt/vyatta/sbin/vyatta-vxlan`, `-addr`, `-bridge`, `-firewall` | Yes | Only the named helper is invoked; no EVPN namespace calls. |
| Static VXLAN templates | `edgeos-vxlan` | `/opt/vyatta/share/vyatta-cfg/templates/interfaces/vxlan/**` | Yes | Existing subtree unchanged. |
| Static interface recognition | `edgeos-vxlan` | `/opt/vyatta/share/perl5/Vyatta/Interface.pm` (diverted original) | Yes | Hash-checked original preserved; EVPN does not add another divert. |
| FRR binaries/libraries | `edgeos-frr-runtime` | `/usr/lib/edgeos-frr/<frr-version>/{bin,lib,share/yang,share/licenses}` | Yes | No `/usr/lib/frr`, `/usr/bin/vtysh`, `/etc/frr` or `/var/run/frr` paths. |
| FRR current pointer | `edgeos-frr-runtime` | `/usr/lib/edgeos-frr/current` symlink | Yes | Points at the packaged version; switched by package upgrade, not by EVPN. |
| EVPN helpers | `edgeos-evpn` | `/opt/edgeos-evpn/sbin/**`, `/opt/edgeos-evpn/libexec/**` | Yes | Only the EVPN reconciler and op-mode wrappers. |
| EVPN config templates | `edgeos-evpn` | `/opt/vyatta/share/vyatta-cfg/templates/protocols/evpn/**` | Yes | Additive top-level tree; no change to `interfaces vxlan`. |
| EVPN op-mode templates | `edgeos-evpn` | `/opt/vyatta/share/vyatta-op/templates/show/evpn/**` | Yes | Read-only status commands; no configuration mutation. |
| EVPN systemd units | `edgeos-evpn` | `/lib/systemd/system/edgeos-evpn-*.service`, `edgeos-evpn.target` | Yes | Not enabled by installation alone. |
| Desired configuration | EdgeOS | `/config/config.boot` | Yes | Single source of truth; no generated FRR config is persistent. |
| Generated FRR config | `edgeos-evpn` | `/run/edgeos-evpn/<instance>/frr/*.conf` | No (tmpfs) | Read-only to daemons; regenerated from EdgeOS config on every reconcile. |
| Runtime state | `edgeos-evpn` | `/run/edgeos-evpn/<instance>/` | No | Generation, lock, resource inventory, last-known-good snapshot. |
| FRR run directory | `edgeos-evpn` / FRR | `/run/edgeos-frr/<instance>/` | No | Private VTY/PID/socket state; mode `0750`, group `vyattacfg`. |
| Logs | systemd journal | journal | Volatile by default | No unbounded private log file; journal policy is an IX-D measurement item. |
| Evidence/test artifacts | Repository | `test/research/**`, `docs/research/**` | Yes | Historical records are not rewritten. |

### 5.2 Network resources

| Resource | Namespace | Owner | Created/deleted by | Must never |
|---|---|---|---|---|
| Physical/VLAN underlay interface | default | EdgeOS | EdgeOS | Be moved, renamed, addressed or deleted by EVPN. |
| Underlay macvlan | EVPN namespace | `edgeos-evpn` | EVPN reconciler | Persist or carry an address in the default namespace after creation; it may be created there and immediately moved. |
| Tenant EdgeOS bridge | default | EdgeOS | EdgeOS configuration | Be created, deleted or flushed by EVPN; its configured ports are untouched. |
| Tenant veth host end | default | `edgeos-evpn` | EVPN reconciler | Be configured in `config.boot` or treated as an EdgeOS interface type. |
| Tenant veth namespace end | EVPN namespace | `edgeos-evpn` | EVPN reconciler | Be attached to any bridge other than its VNI bridge. |
| VNI Linux bridge | EVPN namespace | `edgeos-evpn` | EVPN reconciler | Exist in the default namespace or carry EdgeOS configuration. |
| VXLAN device | EVPN namespace | `edgeos-evpn` | EVPN reconciler | Use a fixed remote, multicast group or dataplane learning in EVPN mode. |
| Local MAC FDB entries | EVPN namespace | kernel bridge | Kernel learning on the tenant veth | Be flushed globally as a recovery shortcut. |
| Remote MAC FDB entries | EVPN namespace | FRR zebra | zebra (`extern_learn`) | Be added or replaced by the static reconciler or an operator script. |
| All-zero flood entries | EVPN namespace | FRR zebra | zebra, one per remote VTEP | Be manually populated or globally flushed. |
| Default-namespace routes | default | EdgeOS NSM/RIBD | EdgeOS | Be changed by FRR or the EVPN reconciler. |
| Namespace routes | EVPN namespace | `edgeos-evpn` / FRR | EVPN reconciler (connected/default) and FRR (if any) | Leak into the default namespace. |
| BGP TCP/179 and VXLAN UDP/4789 | EVPN namespace | FRR/kernel | FRR/kernel | Be proxied into the default namespace. |
| VTY sockets | EVPN namespace | FRR | FRR, private run directory | Listen on TCP or be world-readable. |

### 5.3 FDB ownership contract

* The namespace bridge learns **local** tenant MACs on the tenant veth. The EdgeOS bridge learns the
  same local MACs on its own ports; this is normal L2 duplication, not shared control-plane state.
* The VXLAN device is created with `nolearning`; the VXLAN bridge port is configured with learning
  off. Dataplane source learning must not overwrite control-plane remote state.
* Zebra programs remote MAC-to-VTEP entries and the all-zero replication list with `extern_learn`.
  These entries are not aged out by the kernel's VXLAN cleanup path.
* The EVPN reconciler never adds remote FDB entries. It deletes a VNI device only when the VNI is
  removed or the instance is disabled; deleting the netdevice removes its own FDB entries.
* No component runs `bridge fdb flush`, `ip link show type vxlan` plus broad deletion, or a global
  FDB cleanup. Recovery is scoped to exact owned devices and exact owned entries.
* Static VXLAN and EVPN never share a VNI device or a bridge. A tenant segment must be extended by
  one mechanism, not both.

## 6. Proposed FRR runtime distribution

### 6.1 Source and build identity

| Input | Identity |
|---|---|
| FRR | tag `frr-10.7.1`, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`; GitHub archive SHA-256 `6aaf9d89deb94eeda6acceaa6fe48d8cd365d0908231e58f628538ff49696fc4` |
| Portability corrections | `test/research/frr-mips-align/patches/0001-lib-mgmt_msg-avoid-unaligned-send-side-header-store.patch`, `.../0002-tests-lib-add-mgmt_msg-send-path-serialization-test.patch`; retained as upstream-format patches, no permanent fork |
| Build dependencies | pcre2 10.42; json-c 0.12.1 (GitHub tag archive); libyang 3.13.6; ncurses 6.4; readline 8.2; CMake 3.31.6 (host); Python 3.8.18 (host, build-only) |
| Cross environment | Debian 9.13 `mipsel-linux-gnu` GCC 6.3.0, binutils 2.28, glibc 2.24 sysroot; target loader `/lib/ld.so.1`, target glibc 2.24 |
| Target ABI | ELF32 LSB MIPS32r2, o32, hard-float FPXX; highest required `GLIBC_*` observed 2.19 against target 2.24 |

The exact version of the build container is a packaging input, not a floating tag. The research image
`lochnair/debian-crossenv:mipsel` must be replaced by a digest-pinned image or a version-controlled
Dockerfile with a pinned Debian snapshot in IX-B. The source archives are verified against
`sources.sha256`; the Git commit remains authoritative for FRR.

### 6.2 Private path layout

The runtime is installed under a versioned private prefix; it does not use any stock EdgeOS or
system FRR path.

```text
/usr/lib/edgeos-frr/10.7.1/
├── bin/        mgmtd, zebra, bgpd, staticd, vtysh
├── lib/        libfrr, libmgmt_be_nb, libyang, libjson-c, libpcre2-8,
│               libreadline, libncursesw, libtinfow
├── share/yang/ FRR YANG modules
├── share/licenses/  FRR and dependency licence texts
└── share/edgeos-frr-runtime.manifest  runtime-consumer contract
/usr/lib/edgeos-frr/current -> 10.7.1
```

* Binaries carry an RPATH to the private `lib` directory (or `$ORIGIN/../lib`), verified with
  `readelf -d`. They do not rely on `ld.so.conf`, `LD_LIBRARY_PATH` or the target's `libfrr`.
* No file is installed into `/usr/lib/frr`, `/usr/bin/vtysh`, `/usr/lib/mipsel-linux-gnu/libfrr*`,
  `/etc/frr` or `/var/run/frr`. Stock EdgeOS Quagga/NSM/RIBD files are never replaced.
* `staticd` is shipped for runtime completeness but is not started by EVPN v1. `mgmtd`, `zebra`,
  `bgpd` and the `vtysh` client are the v1 daemon set.
* The runtime package ships no service unit, no generated configuration, no network namespace and no
  startup hook. Installing it alone changes only the filesystem.
* The product build pins the paths, not the research `/usr` layout:
  `--sysconfdir=/etc/edgeos-frr/<version>` (read-only; no generated configuration),
  `--localstatedir=/run/edgeos-frr` (pathspace per instance),
  `--datarootdir=/usr/lib/edgeos-frr/<version>/share`, and
  `--with-yangmodelsdir=/usr/lib/edgeos-frr/<version>/share/yang`. IX-B must verify that mgmtd,
  zebra and bgpd write only under `/run/edgeos-frr/<instance>` and do not create persistent state
  under `/etc`, `/var`, `/var/lib/frr` or `/var/run/frr`; a post-start write audit is an exit gate.

**Versioned path is not simultaneous multi-version support.** The `/usr/lib/edgeos-frr/<version>/`
directory makes the installed identity explicit and keeps upgrades collision-free. The package
installs exactly one runtime version at a time; `/usr/lib/edgeos-frr/current` points to it. Debian
does not co-install two versions of the same binary package, and v1 does not support two consumers
requiring different FRR versions at the same time. A future parallel-version model requires separate
binary package names, separate state/pathspaces and an explicit compatibility/ownership design; the
versioned directory alone does not provide it. Rollback is a package downgrade, not switching
`current` to another installed version.

### 6.3 Runtime-consumer contract

The runtime is a package, not a plugin platform. A consumer (`edgeos-evpn` today; a future routing
application only through a new dependency decision) may rely only on this static contract. There is
no dynamic discovery, plugin API or general-purpose configuration framework.

| Contract element | v1 guarantee |
|---|---|
| Version/build identity | FRR 10.7.1, upstream commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`, proposed product version `10.7.1+edgeos3.0.1.e50-1`, target profile `er-x-edgeos3.0.1-4.14.54-UBNT-mipsel`, and a packaged manifest hash. |
| Private executable paths | `/usr/lib/edgeos-frr/<version>/bin/{mgmtd,zebra,bgpd,staticd,vtysh}`; libraries under `.../lib`; YANG under `.../share/yang`. No `PATH` entry and no stock FRR path. |
| Available daemons | `mgmtd`, `zebra`, `bgpd`, `staticd`, `vtysh`. EVPN v1 starts mgmtd, zebra and bgpd; staticd is shipped but not started; `vtysh` is the client. No watchfrr or other daemon is part of the contract. |
| Instance path convention | `/run/edgeos-frr/<instance>/` for PID/VTY/sockets; consumer state and generated config under `/run/edgeos-evpn/<instance>/`; no `/etc/frr`, `/var/run/frr` or `/var/lib/frr`. One instance per pathspace; consumers do not share an instance path. |
| Compatibility metadata | A static key=value manifest at `/usr/lib/edgeos-frr/<version>/share/edgeos-frr-runtime.manifest` with version, upstream commit, package version, target profile, ABI/glibc closure, daemon list and payload-manifest hash. The consuming package pins the exact runtime version in v1. |
| Consumer obligations | Use only the listed paths/daemons; do not write configuration into the runtime's private prefix or create persistent FRR configuration (the consumer generates its own `/run/edgeos-evpn/<instance>/frr/*.conf`); do not start daemons at package-install time; fail closed if the manifest/version does not match; do not treat `current` as a multi-version selector. |
| Non-goals | No plugin framework, no dynamic daemon discovery, no public plugin ABI, no arbitrary executable injection, no simultaneous multi-version support. A future consumer requires a new dependency/contract decision, not a plugin. |

Proposed manifest shape (IX-B delivers and validates it):

```text
runtime-format=1
frr-version=10.7.1
frr-commit=f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1
package-version=10.7.1+edgeos3.0.1.e50-1
target-profile=er-x-edgeos3.0.1-4.14.54-UBNT-mipsel
abi=mipsel-o32-mips32r2-fpxx
glibc-max-required=2.19
daemons=mgmtd,zebra,bgpd,staticd,vtysh
payload-manifest-sha256=<sha256-of-the-installed-payload-manifest>
```

The manifest is metadata, not an authorization mechanism. The EVPN package still pins the exact
package version and verifies the paths it uses.

### 6.4 Daemon identity and privileges

The physically qualified research build used `--enable-user=root --enable-group=root` and
`--disable-capabilities`. That is the baseline for the first product runtime, because it is the
configuration that has actually executed on the ER-X with the vendor loader/libc and the vendor
kernel.

A network namespace isolates **network state** — interfaces, routes, neighbour/FDB state and the
sockets bound to that namespace — not process credentials or filesystem access. A root process
inside `evpn0` remains host root unless a separate user/capability or OS confinement model is
applied. The namespace is a forwarding-state ownership boundary; it is **not** privilege
separation.

This is a **documented security limitation**, not an endorsement. IX-B must build and evaluate
off-device a variant with a dedicated `frr` user/group and the minimum capabilities (or an equivalent
systemd capability set). IX-D confirms it on the target if the variant is carried forward; adoption
requires that it starts mgmtd, zebra and bgpd inside the namespace, programs FDB state, and survives
restart. If the variant is not qualified, v1 ships the root-in-namespace model with the compensating
controls in the lifecycle document (private paths, private sockets and systemd hardening where
supported) but not privilege separation, and states that limitation explicitly. The runtime must
not silently switch identity models between builds.

### 6.5 Payload and resource envelope

The Phase VI corrected minimal deployment is 20,943,293 bytes / 86 entries / 6,368,017 bytes
compressed (`H` for that research payload, not a product package). The ER-X baseline has roughly
117,328–127,616 KiB (114.6–124.6 MiB) free NAND in the recorded research sessions; the runtime fits,
but there is no margin for
an unbounded log or a second full runtime copy. The product therefore uses one runtime version, a
volatile journal, and no per-daemon persistent log file by default. A rollback to a previous runtime
is a package downgrade, not a second installed copy.

Resource guard thresholds are provisional and derived from the Phase VI physical run: aggregate PSS
warning 48 MiB, aggregate PSS stop 64 MiB, aggregate RSS stop 96 MiB, `MemAvailable` floor 40 MiB,
NAND free floor 50 MiB, product-attributed CPU stop >50% of online-CPU capacity for 60 s after a
60 s settle (with a >95%/30 s startup hard cap), and log-growth stop >1 MiB/min. The target
kernel exposes no cgroup memory controller, so these are monitoring-and-termination guards, not hard
aggregate containment. IX-D must re-measure them for the product topology; they are not a product
qualification.

## 7. Control-plane and dataplane architecture

### 7.1 Layer model

The design keeps the repository's existing six-layer model and adds the control-plane boundary:

| Layer | Where it lives | Address family | Owner |
|---|---|---|---|
| Underlay transport | EdgeOS default namespace, physical/VLAN interfaces | IPv6 in v1 | EdgeOS |
| VTEP endpoint | EVPN namespace macvlan | IPv6 in v1 | `edgeos-evpn` |
| BGP transport | EVPN namespace | IPv6 in v1 | FRR bgpd |
| VXLAN encapsulation | EVPN namespace VXLAN device | Follows VTEP | `edgeos-evpn` creates, kernel forwards |
| Overlay Ethernet | EVPN namespace bridge and VXLAN | Family-independent | kernel + FRR FDB |
| Tenant Layer 3 | EdgeOS bridge in default namespace | IPv4, IPv6 or dual-stack | EdgeOS |
| Management | default namespace | Independent | EdgeOS |

An IPv6 underlay does not imply an IPv6 overlay; the tenant bridge can carry IPv4, IPv6, both or
non-IP Ethertypes. An IPv6 BGP session is not required for the VTEP to be IPv6; in v1 both are IPv6.
The BGP router ID is a 32-bit identifier, not an IPv4 reachability requirement. RDs and RTs may use
ASN notation; a dotted-decimal RD is not an IPv4 transport dependency.

### 7.2 Component responsibilities

| Component | Owns | Does not own |
|---|---|---|
| EdgeOS configuration engine | Desired state, commit ordering, `config.boot` | FRR running state, namespace devices |
| `edgeos-evpn` reconciler | Namespace, macvlan, VNI bridges/VXLAN devices, tenant veths, generated FRR config, service start/stop, mutation lock/generation | EdgeOS bridge, EdgeOS routes, static VXLAN devices, billing/tenant policy |
| FRR mgmtd | Management/config broker inside the namespace | Kernel interfaces, default-namespace state |
| FRR bgpd | BGP sessions, EVPN RIB, type 2/3 advertisement and import | Interface creation, FDB programming |
| FRR zebra | Namespace interface/VNI discovery, remote FDB and flood-list programming | Creating/deleting the VXLAN or bridge devices |
| Linux bridge/VXLAN | Local learning, encapsulation, forwarding, FDB storage | Policy, route selection, configuration |
| EdgeOS NSM/RIBD/IMI | Default-namespace routes, interfaces, RIB | EVPN namespace state |
| Static VXLAN reconciler | `interfaces vxlan` netdevices in the default namespace | EVPN namespace, EVPN FDB, EdgeOS bridges |

The reconciler creates the dataplane objects **before** starting FRR. It does not let zebra create
interfaces. This is deliberate: the physical research used manually created VXLAN/bridge scaffolding,
and zebra programmed only the FDB state; the product keeps that division. It also means a zebra
restart cannot delete the VXLAN devices.

### 7.3 Data path

```text
tenant host
   │
   ▼
EdgeOS bridge (default namespace)          ← tenant Layer 3 (SVI) and policy live here
   │  configured physical/VLAN ports
   │  + EVPN-owned veth host end
   ▼
veth pair  ──────────────────────────────► EVPN namespace
                                             │
                                             ▼
                                       VNI bridge (vb<VNI>)
                                         │            │
                                         │            └── VXLAN vxlan<VNI> (nolearning)
                                         │                  │
                                         │                  ▼
                                         │            IPv6 underlay → remote VTEP
                                         │
                                         └── tenant veth ns end (local MAC learning)
```

The EdgeOS bridge is the tenant Layer 3 boundary. The EVPN namespace does not carry tenant SVIs,
VRFs or L3VNIs in v1. This is why L3VNI, symmetric IRB and type 5 are out of scope: the product
extends an existing Layer 2 segment; it does not route between EVPN VNIs.

### 7.4 Control path

1. The namespace bridge learns a local tenant MAC on the tenant veth.
2. Zebra sees the local MAC/VNI state and bgpd originates EVPN type 2 (MAC-only and MAC/IP when the
   tenant address is known) with the configured RD/RT.
3. bgpd originates type 3 (IMET) with the IPv6 VTEP address and ingress-replication PMSI.
4. A remote type 3 adds one all-zero FDB destination per remote VTEP; a remote type 2 adds the
   remote MAC-to-VTEP entry on the VXLAN device and the bridge-master entry.
5. Withdrawal removes the exact remote entries; a VTEP failure removes its flood destination.
6. A local tenant MAC move is handled by normal bridge learning and BGP withdrawal/re-advertisement.
   Native FRR MAC Mobility behavior is preserved; the product adds no sequence-control knob. Complete
   sequence-number processing and competing-advertisement resolution are **unqualified**. The
   physical research observed relocation and FDB replacement but no sequence increment; IX-C and
   IX-D record competing-advertisement behavior without claiming a complete sequence implementation.

FRR 10.7.1 supports the per-VNI `rd` and repeatable `route-target import/export` commands under
`address-family l2vpn evpn` (verified against the pinned source, `I`). The generated configuration
uses `advertise-all-vni` with explicit per-VNI blocks; only VNIs created by the reconciler exist in
the namespace, so "all" is bounded by the product's own devices.

### 7.5 Why a dedicated namespace

The Phase IV ownership assessment found that FRR zebra and the EdgeOS Quagga-family/NSM stack share
kernel protocol identifiers and netlink state; separate PID/VTY sockets are not an ownership
boundary. A native FRR in the default namespace would create a second Zebra-family writer for
routes, neighbors and FDB state. Replacing the EdgeOS routing stack is a much larger project and is
not justified by the evidence. An external FPM/custom-agent design would need a new local-MAC/FDB
synchronization protocol and failure recovery; the investigated FRR 10.7.1 interfaces do not provide
the full bidirectional contract without a custom agent.

The dedicated namespace is the only architecture with a demonstrated narrow ownership boundary: FRR
sees only the macvlan, tenant veth and VXLAN/bridge devices placed in its namespace; the default
namespace's routes, interfaces and FDB are inaccessible. This is the architecture physically
exercised in Phases V and VI, not a new hypothesis.

### 7.6 What the namespace does not protect

The namespace is not a firewall. EVPN traffic is not covered by EdgeOS interface policy in every
path: traffic sent from the namespace directly to an on-link peer or an external underlay router
bypasses the EdgeOS IP stack, while a namespace default route via an EdgeOS-owned address is
forwarded by EdgeOS and may be seen by its forward/local policy, conntrack and HNAT. Bridge-
forwarded tenant traffic is a separate path and is not covered by routed firewall hooks. The EVPN
package does not install a namespace firewall in v1. Underlay and tenant VLANs must be segmented and
trusted at the switch/EdgeOS boundary, and the operator must not expose BGP/179 or VXLAN/4789 to
untrusted networks. This is a v1 security limitation, recorded in the lifecycle document and in the
support matrix at IX-E. A namespace-local base policy is a candidate for a later milestone, not a
hidden v1 feature.

The boundary is deliberately narrow:

| Concern | Network namespace | Process/filesystem privilege |
|---|---|---|
| Default-namespace interfaces, routes and FDB | Isolated from FRR | Not applicable |
| UID/GID/capabilities | Shared host credentials | Host root unless a dedicated user/capability model is qualified |
| Filesystem, signals, IPC | Not isolated | Host-visible |
| VTY/mgmtd sockets | Private Unix sockets in the host run directory | Access limited by socket owner/mode, not by the network namespace; no TCP VTY |
| Underlay listeners | BGP/179 and VXLAN/4789 bind inside the namespace and are reachable on the underlay segment via the macvlan | No BGP/VXLAN authentication in v1; external ACL/segmentation is required |
| EdgeOS firewall/HNAT | Path-dependent: direct on-link/external-router traffic bypasses the EdgeOS IP stack; EdgeOS-owned gateway traffic is forwarded; bridge-forwarded tenant traffic is separate | No namespace firewall in v1; EdgeOS policy is not a complete EVPN policy |

Namespace isolation is a network-state ownership boundary, not a complete security policy. Do not
describe the product as sandboxed or least-privilege while the root-in-namespace baseline applies.

## 8. Namespace attachment model

### 8.1 Names and layout

For an EVPN instance `evpn0` and VNI `5001`. The namespace bridge is `vb<VNI>`, deliberately
distinct from the EdgeOS tenant bridge `br<N>`, which lives in the default namespace and is owned by
EdgeOS:

| Object | Name | Namespace |
|---|---|---|
| Network namespace | `evpn0` | — |
| Underlay macvlan | `evpn0-u` | `evpn0` |
| VNI bridge | `vb5001` | `evpn0` |
| VXLAN device | `vxlan5001` | `evpn0` |
| Tenant veth, namespace end | `t5001` | `evpn0` |
| Tenant veth, EdgeOS end | `e0t5001` | default |
| FRR runtime directory | `/run/edgeos-frr/evpn0/` | host filesystem |
| EVPN state directory | `/run/edgeos-evpn/evpn0/` | host filesystem |

The reconciler derives every name from the instance and VNI; it does not accept arbitrary interface
names. It validates the resulting name length (Linux `IFNAMSIZ` 15) and fails closed if a derived name
would exceed it. The tenant veth host name uses the numeric instance suffix (`e0t5001`), not the full
instance name, to preserve headroom for an 8-digit VNI.

### 8.2 Underlay attachment

* The parent is an existing EdgeOS interface in the default namespace, normally a VLAN SVI
  (`switch0.<vlan>`) or a physical port. A bridge device as parent is not supported in v1. The
  parent check is on the parent's own link kind/master, not on its lower device; a VLAN SVI on a
  switch whose lower device is a bridge is not rejected solely because the lower device is a
  bridge. IX-C verifies the target's `switch0.<vlan>` form.
* The EVPN reconciler creates a macvlan on the parent, moves it into the namespace, assigns the
  configured IPv6 VTEP address/prefix, and optionally installs a default route via the configured
  gateway. The parent remains EdgeOS-owned and is not addressed, renamed or moved. The macvlan mode
  is a fixed product constant (initially `bridge`), not a configuration knob; IX-C validates the
  mode against the target and the switch behaviour.
* The VTEP address exists only in the namespace. The default namespace must not have the same
  address. The address is global unicast; link-local, multicast, loopback and IPv4-mapped addresses
  are rejected.
* MTU: the macvlan inherits the parent MTU. The VNI MTU defaults to 1430 (IPv6 underlay, 1500-byte
  path) and is validated against the platform maximum and the underlay path; an explicit MTU is
  authoritative. The tenant veth and namespace bridge are set consistently with the VNI MTU.
* The research used exactly this macvlan-underlay pattern on the ER-X (`H`), including an IPv6
  underlay and BGP/VXLAN transport. The product adds ownership checks, naming, address assignment and
  lifecycle; it does not change the dataplane primitive.

### 8.3 Tenant attachment

* Each VNI has one existing EdgeOS bridge (`interfaces bridge brN`) as its tenant attachment. The
  operator configures that bridge, its physical/VLAN ports and its Layer 3 addresses in normal EdgeOS
  syntax. The EVPN package does not create or modify the bridge. EdgeOS retains exclusive ownership of
  the bridge, its ports, addresses, FDB and Layer 3 state; `edgeos-evpn` never creates, deletes or
  flushes the bridge or reconfigures its EdgeOS-owned ports/VLANs/addresses, and only adds/removes its
  exact veth host end.
* The EVPN reconciler creates a veth pair. The default-namespace end is enslaved to the configured
  EdgeOS bridge; the namespace end is enslaved to the VNI bridge. The namespace bridge also contains
  the VXLAN device.
* This is **not** VLAN-to-VNI mapping. The EdgeOS bridge presents one Layer 2 segment to the VNI; the
  package does not map VLAN IDs to VNIs, does not configure VLAN tags on the VXLAN device and does not
  expose a per-VLAN sub-interface.
* MTU: the tenant EdgeOS bridge and its tenant SVIs/ports must be sized to the VNI MTU (the examples
  use 1430). The reconciler reads the tenant bridge's effective MTU and rejects a value greater than
  the VNI MTU; the tenant veth, namespace bridge and VXLAN are set to the VNI MTU.
* The veth approach was chosen because the ER-X vendor kernel's macvlan-as-bridge-port path was
  physically blocked in the Phase VII research (`P03`, 100% loss for physical ingress), while veth
  bridge ports and VXLAN were exercised in the namespace experiments. Moving a physical interface
  into the namespace would take it away from EdgeOS ownership and is not selected.
* **IX-C implementation gate:** EdgeOS's bridge reconciliation must not remove the unconfigured veth
  port when it re-applies the bridge configuration, including after adding/removing another bridge
  member or changing a bridge address. EdgeOS retains exclusive ownership of the bridge and its FDB.
  If the test fails, IX-C stops and returns to the maintainer with either a minimal EdgeOS bridge
  template extension or a dedicated attachment-interface design; no silent redesign. This is the
  highest-risk unvalidated assumption in the architecture.

### 8.4 Namespace and service plumbing

* The namespace is created with `ip netns add evpn0` and is private to the instance. All device
  creation/move operations are idempotent and ownership-checked by name, kind, peer and namespace.
* Daemons are started with `ip netns exec evpn0 ...` (or an equivalent verified namespace entry),
  with private FRR paths and a private FRR pathspace. The design does not depend on systemd
  `NetworkNamespacePath=` being available on EdgeOS 3.0.1; IX-B/IX-C must verify the exact mechanism.
* `edgeos-evpn` owns the namespace and all devices in it. It does not adopt an existing namespace or
  an existing device it did not create. A namespace with the expected name but no ownership record
  is a fail-closed condition, not a rebuild target.
* The veth host end is the only EVPN-created object in the default namespace. Its peer must be in the
  owned namespace; its exact name must match the ownership record before it is removed from the
  EdgeOS bridge.

## 9. Compatibility and migration strategy

### 9.1 Static VXLAN

* `interfaces vxlan` syntax, defaults, lifecycle and firewall behaviour are unchanged.
* Static users can install/upgrade `edgeos-vxlan` and `edgeos-vxlan-kmod` without
  `edgeos-frr-runtime` or `edgeos-evpn`.
* The `edgeos-vxlan` payload is unchanged for the first coordinated EVPN release; only the package
  version and changelog change. The kernel payload is unchanged; its package version follows the
  coordinated product version.
* A static VXLAN and an EVPN VNI must not extend the same tenant segment. The package does not detect
  this semantic overlap; the support boundary states it.

**Preserved static contracts (no change in IX-A or IX-B):**

| Contract | Preserved behavior |
|---|---|
| `edgeos-vxlan` dependency line | `${misc:Depends}`, `edgeos-vxlan-kmod (= ${binary:Version})`, `vyatta-cfg-system`, `vyatta-cfg-firewall (= 1:0.14.14+t5862406.er.3.0.1.5fd48fe)`, `iptables`, `libvyatta-cfg1 (= 1:1.0.18+t5862406.er.3.0.1.ef8cbcb)`; no FRR/EVPN dependency. |
| Kernel-module package | Same payload paths, vendor `udp_tunnel.ko` divert and module-load behavior; the `.ko` payload is unchanged. If a coordinated release bumps the package version, the `.deb` checksum and `install.sh` pins are updated together. |
| Static templates/helpers | `interfaces vxlan`, firewall, bridge and address behavior unchanged. |
| `install.sh` default path | Firmware/kernel check, pinned SHA-256 static assets, kernel + integration packages in one `dpkg` transaction; no runtime/EVPN install unless an explicit additive EVPN profile is added in IX-E. |
| Static removal gates | Existing `interfaces vxlan`/live-interface removal rules remain; EVPN does not relax them. |

### 9.2 Configuration schema

* `protocols evpn <instance>` is an additive top-level tree. It does not reuse `protocols bgp`,
  because that tree belongs to the EdgeOS Quagga-family stack and is not the private FRR runtime.
* Future advanced features extend the schema with new child nodes (for example an L3VNI/VRF node) or
  new values; existing v1 keys remain valid. Do not add placeholder knobs for unsupported features.
* The schema is IPv6-only for VTEP/BGP in v1. Adding IPv4 later widens the leaf types; it does not
  change the tree shape.
* RD and RT use ASN notation where possible. A dotted-decimal RD is permitted by FRR but is not an
  IPv4 connectivity requirement; examples use `65010:5001`.

### 9.3 Package and version compatibility

Proposed initial versioning (final assignment at IX-E):

| Package | Proposed version | Note |
|---|---|---|
| `edgeos-evpn` | `0.5.3+edgeos3.0.1.e50` | Product package; static dependencies remain `0.3.1+edgeos3.0.1.e50`. |
| `edgeos-frr-runtime` | `10.7.1+edgeos3.0.1.e50-1` | Upstream FRR version + target suffix + Debian revision. |

`edgeos-evpn` pins the exact product and runtime versions for the first release. A future ABI
package can relax the runtime pin; the product schema version can then evolve independently. Do not
promise cross-version downgrade compatibility: a downgrade is a package transaction with the previous
versions, and the configuration schema must be compatible with both.

The platform boundary remains EdgeOS 3.0.1 build 5862409, kernel 4.14.54-UBNT, `mipsel`. The packages
refuse installation on other firmware/kernels. The FRR runtime's target ABI and glibc symbol closure
are verified; target-kernel patching, other EdgeOS builds and other MIPS/ARM targets are not claimed.
The versioned runtime directory is a layout property, not parallel-install support: one
`edgeos-frr-runtime` version is installed at a time.

### 9.4 Research-to-product migration

* Do not copy research harness scripts, rollback scripts or watchdog scripts into product code.
  Reuse the **mechanisms** (generation-bound authorization, ownership inventory, fail-closed gates)
  and rewrite them with product paths, tests and error handling.
* The research FRR payload is a build input, not the package. IX-B rebuilds it under the private
  prefix with the product configure options, licensing files and reproducible-build contract.
* The research namespace topology is a reference, not the product topology. The product's tenant
  veth-to-EdgeOS-bridge model and `protocols evpn` schema must be validated independently.
* Historical research records remain true for their dates; do not rewrite them when product evidence
  arrives. Add a new record and link it from the support matrix.

### 9.5 Removal and rollback

* `edgeos-evpn` removal is refused while `protocols evpn` exists in `config.boot` or while an owned
  EVPN namespace/device is live. The operator deletes the configuration, commits and saves first, as
  with static VXLAN.
* Removing `edgeos-evpn` stops its units, deletes only its namespace and owned devices, removes its
  veth host ends from the EdgeOS bridges, and leaves the EdgeOS bridges, static VXLAN and default
  namespace untouched.
* Removing `edgeos-frr-runtime` is refused while `edgeos-evpn` depends on it. Removing it after EVPN
  removal deletes only private runtime files.
* Removing `edgeos-vxlan` is refused while `edgeos-evpn` depends on it. Static VXLAN removal rules are
  unchanged.
* A failed upgrade must leave either the previous working runtime/config or a stopped, fail-closed
  service; it must not leave a half-configured namespace silently forwarding. The lifecycle document
  defines the compensating operations.

## 10. Reproducible build and licensing requirements

### 10.1 Build contract

The existing reproducible-build contract covers the two static packages. The FRR runtime adds a
cross-build step and a new binary package; it must meet the same principles without changing the
current release infrastructure in this assignment.

Required for IX-B:

1. **Pinned inputs.** FRR commit + archive hash, two patch hashes, every dependency archive hash,
   host Python/CMake versions, cross-toolchain identity and target glibc/sysroot identity. Extend
   `test/research/frr-mips-build/sources.sha256` or create a product build manifest; do not rely on
   a floating container tag.
2. **Fixed build paths.** Build in a fixed container path (for example `/build/edgeos-frr`) and use
   `-fdebug-prefix-map`; verify no build-tree path remains in RPATH, debug paths or embedded strings.
3. **Deterministic payload.** Normalise staged file ownership, modes and mtimes; use deterministic
   `ar`/`tar`/`gzip` (`gzip -n`); strip with the target `strip`; keep build IDs content-derived.
4. **Two independent builds.** Build twice in different paths/times, compare the runtime payload and
   the `.deb` at member level, and record the comparison. A single build is not reproducibility
   evidence.
5. **Package metadata.** `Architecture: mipsel`, target dependency closure, `debian/copyright`,
   `debian/changelog`, `README` and licence files inside the package. The package must install with
   the target `dpkg`/gzip compatibility used by the existing packages.
6. **Provenance.** `.buildinfo`/`.changes` where the existing release tooling supports them; an SBOM
   or dependency manifest for the runtime closure; no artifact is published by IX-B.
7. **Isolation.** The build does not download at build time beyond the pinned input cache; no
   network is needed after inputs are staged; no host tool is assumed without a recorded version.

The existing static release lifecycle (`ci.yml`, `release.yml`, candidate manifest, attestations)
must not be modified as part of IX-A. IX-E integrates the new packages into that lifecycle with
maintainer approval; it does not weaken the existing static gates.

### 10.2 Licensing matrix

The runtime is a composite distribution. The package copyright must be accurate per file/binary.

| Component | Licence | Obligation / note |
|---|---|---|
| FRR 10.7.1 source/binary | GPL-2.0-or-later (composite work; individual files vary: GPL-2.0-or-later, ISC, BSD-2/3, LGPL-2.1-or-later) | Provide complete corresponding source, build scripts and the two local patches; preserve notices. |
| `vtysh` linked with readline 8.2 | GPL-3.0-or-later (readline is GPL-3.0-or-later; FRR is GPL-2.0-or-later, which permits GPLv3 combination) | Ship GPLv3 text, readline source and the combined-work source offer; do not describe the whole runtime as GPL-2.0-only. |
| libyang 3.13.6 | BSD-3-Clause | Preserve notice. |
| json-c 0.12.1 | MIT | Preserve notice. |
| pcre2 10.42 | BSD-3-Clause | Preserve notice. |
| ncurses 6.4 / tinfo | MIT-style (ncurses licence) | Preserve notice. |
| libatomic/libgcc_s | GCC Runtime Library Exception | Target-provided; do not redistribute unless packaged. |
| glibc/libm/libpthread/librt/libdl/libcrypt | LGPL-2.1-or-later | Target-provided; not redistributed. |
| `edgeos-evpn` scripts/templates | GPL-2.0-only (repository licence) | Compatible with the GPL-2.0-or-later runtime; keep the existing repository licence. |

The repository must not vendor the FRR source tree. GPL compliance is satisfied by a source package
or a written offer plus a verifiable, hash-pinned source recipe; the exact mechanism is a packaging
decision in IX-B. The two local patches are part of the corresponding source. The upstream
submission plan (`test/research/frr-mips-align/UPSTREAM-SUBMISSION-PLAN.md`) remains the route to
removing the patch carry; no upstream PR is created by this assignment.

### 10.3 Security-update lifecycle

* The FRR runtime version is independently identifiable and pinned. A security update means a new
  runtime build/version, a coordinated `edgeos-evpn` dependency update and a release candidate; it
  does not mean editing binaries in place.
* The build manifest records the upstream commit and patches. A rebase to a newer FRR release is a
  separate milestone until the schema/ABI compatibility is re-qualified.
* EdgeOS 3.0.1 is the fixed target. Upstream FRR fixes that assume newer kernels or glibc may not be
  applicable; each update is qualified against the target, not assumed.
* The runtime package's `debian/copyright` and source offer are updated with every version.
* No unauthenticated update channel is introduced. The existing installer/checksum/release
  verification model applies when IX-E integrates the new packages.

## 11. Phased implementation plan

Each milestone delivers usable implementation progress, not another architecture document. The
milestones are sequential; IX-D requires explicit hardware authorization.

### IX-B — reproducible FRR runtime package

**Goal:** produce `edgeos-frr-runtime` as a reproducible, privately installed, licence-complete
package that starts nothing on install, and verify the exact EdgeOS 3.0.1 service-management and
package-manager facilities that IX-C will rely on.

**Deliverables:**

* Product build scripts under a new `scripts/` or `build/` path (not a change to the trusted release
  workflow), a pinned build image, a source manifest and the two retained patches.
* `debian/` metadata for `edgeos-frr-runtime`: `mipsel`, private paths, runtime dependencies,
  `debian/copyright`, changelog, licence/source files.
* A staged payload containing mgmtd, zebra, bgpd, staticd, vtysh, libfrr, libmgmt_be_nb, libyang,
  json-c, pcre2, readline, ncurses/tinfo and YANG, with RPATH/ELF verification.
* A no-daemon install/uninstall test and a package payload test that proves no stock EdgeOS path is
  touched.
* A firmware capability record for the exact EdgeOS 3.0.1 image: the systemd version and the unit
  directives actually supported (`After`/`Wants`/`PartOf`, `Restart`/`StartLimit*`, `ExecStartPre`,
  `RuntimeDirectory`, `WatchdogSec`, `ProtectSystem`/`PrivateTmp`/`NoNewPrivileges`, journald
  rate-limit features, `journalctl` behaviour); namespace entry (`ip netns exec` and whether
  `NetworkNamespacePath=` exists); cgroup memory-controller availability; and the dpkg version and
  behavior for multi-package install/upgrade/remove, `preinst`/`postinst`/`prerm`/`postrm` ordering,
  exact-dependency removal refusal, `dpkg-divert`, architecture handling, gzip `.deb` compatibility
  and a failed transaction. This is a verification record, not a new abstraction.
* A two-build reproducibility comparison and a source-offer artefact.
* A dedicated-user/capability evaluation report. If it fails, the root-in-namespace limitation is
  recorded in the package README and support boundary.

**Exit gates:**

* package installs on a clean EdgeOS rootfs/emulated environment without starting a service;
* `ldd`/loader closure resolves through the target loader; `vtysh --version`/daemon `-v` execute;
* no file collision with `/usr/lib/frr`, `/usr/bin/vtysh`, `/etc/frr`, `/var/run/frr` or EdgeOS
  libraries;
* every service-management directive and package-manager behavior used by the design is verified
  against the exact EdgeOS 3.0.1 rootfs in emulation (`S`), with target confirmation at IX-D, or a
  documented fallback is selected before IX-C relies on it;
* a four-package install/upgrade/remove transaction and at least one failed transaction are exercised
  in the emulated/target environment, including dependency-removal refusal;
* a post-start filesystem audit shows no daemon write to `/etc`, `/var/lib/frr`, `/var/run/frr` or
  another persistent path outside the package; runtime state stays under `/run/edgeos-frr/<instance>`;
* two independent builds match at member level;
* licence/source package review passes;
* the existing 376-check static suite remains green.

**Evidence class:** `A`/`N` (build, install, ELF), no `H` claim.

### IX-C — native EdgeOS EVPN configuration and reconciliation

**Goal:** implement the `protocols evpn` schema, reconciler, namespace/device ownership, generated
FRR config and service lifecycle, and prove the two-VTEP and route-reflector topologies off-device.

**Deliverables:**

* Templates for `protocols evpn` with validation and an `end:` reconciler; op-mode `show evpn`
  templates.
* `evpn-reconcile` and helpers: namespace/macvlan/veth/VXLAN/bridge creation, ownership inventory,
  generation/lock/deadline authorization, fail-closed partial-failure handling, disable/removal.
* Generated `mgmtd.conf`, `zebra.conf`, `bgpd.conf` from `config.boot`; no persistent FRR config.
* systemd units for reconcile, mgmtd, zebra, bgpd, guard and target; install does not enable. The
  units use only directives verified in IX-B; if a directive or namespace-entry mechanism is
  unavailable, the documented fallback is used (for example an `ip netns exec` wrapper).
* Tests: template/unit tests, mock EdgeOS API, namespace tests with the real runtime, failure
  injection (invalid config, partial device creation, daemon crash, namespace loss, underlay loss,
  stale generation).
* An EdgeOS bridge-reconciliation test: add and remove another bridge member and change a bridge
  address while EVPN is running; verify the EVPN veth host end remains attached and the VNI path
  stays up. EdgeOS retains exclusive bridge ownership.
* A two-VTEP competing-advertisement test: both VTEPs advertise the same MAC/IP concurrently;
  record native FRR selection/withdrawal behavior. Do not add a product MAC Mobility knob and do not
  claim complete sequence processing.
* A two-VTEP namespace topology and an external RR/GoBGP interoperability control. This is `N`/`A`,
  not hardware.

**Exit gates:**

* static VXLAN and its 376-check suite remain unchanged and green;
* the reconciler never mutates the default namespace beyond its exact veth host ends;
* FRR programs remote FDB/flood state and tenant traffic crosses the VNI in a namespace test;
* a disabled instance starts no daemon and creates no namespace;
* an invalid config or missing prerequisite fails closed before mutation;
* the EdgeOS-bridge test passes across add/remove of another member and a bridge address change; the
  EVPN veth host end remains attached. If it fails, IX-C is blocked and escalates with a documented
  fallback; no silent redesign;
* competing-advertisement behavior is recorded; no complete MAC Mobility sequence claim is made
  without evidence;
* a review pass covers namespace isolation, CI security and evidence accuracy.

**Evidence class:** `A`/`N`; `I` for templates/schema.

### IX-D — physical installation and lifecycle qualification

**Goal:** qualify the packages and lifecycle on the supported ER-X with explicit maintainer
authorization, without using the production router unless the maintainer explicitly authorizes that
session.

**Deliverables:**

* Install/upgrade/downgrade/uninstall/reboot records for the four-package transaction.
* Two-site and three-site IPv6 EVPN topologies, external RR, multiple remote VTEPs, BGP session loss,
  daemon crash/restart, mgmtd/zebra restart, namespace loss, underlay loss, invalid config, partial
  init, disable/re-enable.
* A competing-advertisement / MAC Mobility observation with two physical or reference VTEPs
  advertising the same MAC/IP concurrently; record native FRR behavior and explicitly state whether
  sequence processing was observed. This is an observation, not a product sequence implementation.
* Resource measurements (RSS/PSS, `MemAvailable`, NAND, CPU, log growth, boot time) against the
  provisional guard thresholds.
* Firewall/HNAT interaction record: characterize which EVPN paths are seen by EdgeOS policy,
  conntrack and HNAT and which bypass the EdgeOS IP stack; document the security/performance
  consequence. Do not claim a universal bypass. No EdgeOS firewall change is made without
  authorization.
* Listener/socket exposure: verify BGP/179 and VXLAN/4789 are absent from the default namespace and
  bound inside the owned namespace; verify VTY/mgmtd sockets are private Unix sockets with no TCP
  VTY; verify the op-mode wrapper does not expose a general shell.
* Packet capture/evidence, cleanup and production restoration verification. No production
  configuration mutation without authorization.
* An updated support matrix and a new dated qualification record; historical records are not
  rewritten.

**Exit gates:**

* all lifecycle scenarios either pass or are explicitly recorded as unsupported/skipped; a missing
  privilege or capture is not a pass;
* no default-namespace route/FDB/interface change outside the EVPN-owned veth host ends;
* no unbounded log growth, OOM, kernel error or stale forwarding state after a failed operation;
* static VXLAN continues to work before/after EVPN install/removal;
* rollback/restore returns the router to the recorded baseline;
* competing-advertisement behavior is observed and recorded, or explicitly skipped; no complete
  sequence-processing claim without evidence;
* maintainer review of the hardware record.

**Evidence class:** `H` for the tested topology; `—` for anything not executed.

### IX-E — experimental EVPN-enabled release preparation

**Goal:** prepare an experimental release candidate that static and EVPN users can install
explicitly, without publishing or changing historical releases.

**Deliverables:**

* Installer profile for EVPN (`install.sh --profile evpn` or a separate pinned installer) that
  verifies firmware/kernel, installs kmod → runtime → static → EVPN in one transaction, and does not
  enable an unconfigured instance. Static default behaviour is unchanged. The EVPN profile is
  additive: it does not alter the default static package set, the static SHA-256 pins or the
  one-transaction static behavior.
* Canonical build/validation integration for the new packages, with the existing static gates
  preserved. Release candidate manifest, SBOM, source offer, licence review and reproducibility
  record.
* Extend the release policy/candidate/SBOM package lists for the four-package set, including
  `release/release-policy.json` (`release.requiredAssets`), `scripts/build-release-candidate.sh`
  (the SBOM and artifact lists), `scripts/validate-candidate.sh` and `scripts/verify-release.sh`;
  preserve the existing two-package static gates and fail-closed behavior.
* Release notes/support-boundary update: v1 scope, IPv6-underlay-only, no L3VNI/IRB/type 5/
  multihoming/SVD/offload, namespace firewall/HNAT limitation, root-in-namespace status if not
  replaced, resource thresholds, evidence classes.
* A release candidate artifact set and validation record; no publication, tag or merge without
  explicit maintainer authorization.

**Exit gates:**

* candidate install/remove on a clean supported target or recorded hardware session;
* static upgrade path unchanged;
* release validators pass with the new package set;
* source/licence/reproducibility evidence is complete;
* maintainer approves publication separately.

**Evidence class:** `A`/`N6-R-P` for candidate package checks; `H` only where IX-D covered it.

### Cross-cutting work

* Keep the static 376-check baseline green; add EVPN checks without weakening dual-stack or IPv4
  coverage.
* Run an independent review for namespace isolation, CI security and qualification accuracy.
* Do not start another general performance study. Performance questions are limited to the resource
  guards and the forwarding sanity checks needed for lifecycle qualification.
* Do not restructure the repository, change `ci.yml`/`release.yml`, publish, tag or merge without
  authorization.

## 12. Alternatives considered and decision record

| Alternative | Why not selected |
|---|---|
| Native FRR in the default namespace | Two Zebra-family writers share routes, interfaces, neighbors and FDB; no demonstrated narrow ownership boundary on 4.14.54-UBNT; high risk to the production EdgeOS stack. |
| Replace the EdgeOS routing stack with FRR | Large integration project across Vyatta configuration, NSM/RIBD/IMI, hardware and lifecycle; not justified by the evidence and outside product scope. |
| External control plane + local FPM/custom agent | The investigated FRR 10.7.1 interfaces do not provide full bidirectional local-MAC/FDB synchronization without a custom agent; the agent would own learning, withdrawal, replay, reconnect and partial-programming recovery. Not a smaller design. |
| Single VXLAN device (SVD) / collect-metadata | The target kernel contains the metadata path, but SVD is not qualified and would change the FDB/service model. One device per VNI is the physically exercised design. |
| L3VNI/IRB/type 5 in v1 | Requires VRF (`CONFIG_NET_VRF` is not set in the shipped kernel), a different dataplane and a larger configuration schema. Deferred. |
| EVPN multihoming | Not implemented. |
| Complete MAC Mobility sequence processing / competing-advertisement resolution | Unqualified, not intentionally disabled; native FRR behavior is preserved and no product knob is added. Deferred to future protocol qualification. |
| Hardware VXLAN offload / HNAT acceleration | No hardware VXLAN offload was observed; namespace VXLAN traffic was not HNAT-accelerated in the qualified research topology. Software forwarding is the qualified path. |
| Separate repository or rename | Explicitly out of scope; the product must remain one repository with optional packages. |
| Extract shared code into a new package now | Small shared surface, required dependency already exists, and a new package would add install/version complexity without a demonstrated second consumer. Deferred. |
| Merge EVPN into `edgeos-vxlan` | Breaks the static package's independence and hides the FRR runtime's licensing/lifecycle. Rejected. |
| IPv4 EVPN underlay/BGP in v1 | Not qualified; the product is IPv6-first. The schema can widen later without breaking v1. |
| Root-in-namespace as a permanent security model | It is the qualified baseline, not the target. IX-B must evaluate a dedicated user/capability model; if not qualified, the limitation is explicit. |
| Simultaneous FRR runtime versions | Versioned directories do not provide co-installation; v1 installs one runtime version. Future parallel versions require separate binary packages, state paths and an explicit compatibility/ownership design. |

**What would change this decision:** a demonstrated ownership boundary for native FRR in the default
namespace; a qualified tenant attachment model that does not use a veth to an EdgeOS bridge; a
qualified dedicated-user FRR runtime; a target kernel with VRF and the required EVPN features; or a
maintainer decision to narrow/expand v1 scope. None of these is assumed by the architecture.

## 13. Risks and blockers

| Risk / blocker | Impact | Mitigation / gate |
|---|---|---|
| EdgeOS bridge reconciliation removes the unconfigured veth port | Tenant attachment breaks after an unrelated bridge commit, including a member/address change. | IX-C is implementation-blocked until the add/remove-member and bridge-address test passes; on failure, escalate with a documented fallback; do not silently switch. |
| EdgeOS firewall/HNAT coverage is path-dependent for namespace traffic | Some EVPN paths bypass the EdgeOS IP stack; others are forwarded by EdgeOS. Security and performance expectations differ from static VXLAN. | IX-D characterizes the paths; explicit support-boundary statement; segment/trust the underlay; namespace firewall is a later milestone. |
| Root-in-namespace FRR | Larger blast radius if a daemon is compromised; the network namespace does not isolate UID/GID, capabilities, filesystem or IPC. | Private namespace/pathspace, private sockets and systemd hardening are defense in depth, not a sandbox; IX-B evaluates a dedicated user/capability build; the limitation is stated if not adopted. |
| Namespace mistaken for a complete security boundary | Underlay listeners or management sockets may be treated as isolated when they are not. | Document BGP/179 and VXLAN/4789 exposure, private Unix VTY/mgmtd sockets, no TCP VTY, and path-dependent EdgeOS firewall/HNAT coverage; require underlay segmentation or ACLs. |
| FRR patches not upstream | Maintenance burden on every FRR update. | Two patches are kept with source/provenance; upstream submission plan exists; no permanent fork. |
| Readline GPLv3 | Licence compliance complexity for `vtysh`. | Accurate composite copyright, GPLv3 text, readline source and corresponding-source offer; legal/package review in IX-B. |
| No cgroup memory controller | Resource guard is monitoring/termination, not hard containment. | Provisional thresholds, fail-closed stop, IX-D measurement; no claim of hard isolation. |
| Resource budget not product-qualified | A two-VTEP product topology may differ from the research topology. | IX-D measures PSS/RSS/NAND/CPU/log at idle, convergence, withdrawal and failure; thresholds are adjusted only with evidence. |
| No physical access in IX-A | All product claims remain proposal/off-device. | IX-D requires explicit authorization; no hardware claim is made here. |
| EdgeOS config engine is not atomic | Failed commit can leave a partial configuration. | Template validation, pre-mutation checks, owned-resource rollback, "do not save after failure" rule, no global cleanup. |
| EdgeOS systemd/dpkg behavior differs from the generic Debian 9 baseline | Unit directives, namespace entry or multi-package transactions may fail on the vendor image. | IX-B verifies the exact firmware's systemd/dpkg facilities and transaction ordering before IX-C relies on them; use documented fallbacks; do not infer behavior from a generic Debian 9 system. |
| Namespace loss / stale state | Remote FDB may be stale or forwarding may blackhole. | Guard takes owned VXLAN ports down on control-plane failure; reconcile recreates the namespace/devices; FRR reprograms FDB. No broad flush. |
| NAND/payload pressure | Two runtime copies or unbounded logs could exhaust flash. | One runtime version, volatile journal, no persistent per-daemon log, NAND guard. |
| IPv6-only management/acquisition not solved | EVPN install/management still needs the existing IPv4-capable path. | State the limitation; Level C/D are not claimed; do not make IPv4 a dataplane prerequisite. |
| Existing `ip -d` display defect | Human-readable VXLAN attribute diagnostics can mislead; not every JSON field has independent EVPN evidence. | EVPN uses its ownership record, `ip -j link show` for existence/kind, and FRR/bridge views; it does not parse human `ip -d` output. The exact EVPN JSON field set and `bridge` views are an IX-C gate; do not generalize the static VXLAN `ip -j -d` result to every EVPN attribute. |
| MAC Mobility sequence processing unqualified | Complete sequence-number processing and competing-advertisement resolution are not qualified; native FRR behavior is preserved. | No product knob disables it; add competing-advertisement qualification to IX-C and IX-D; state the limitation; do not claim sequence processing without evidence. |

## 14. Review checklist and open items

Before implementation is approved, the maintainer should confirm:

1. The four-package boundary and the no-shared-package decision (§3).
2. The dedicated-namespace ownership model and the tenant veth-to-EdgeOS-bridge assumption (§7, §8).
3. The IPv6-underlay-only v1 scope and the explicit non-claims (§1, §9).
4. The root-in-namespace baseline and whether IX-B must block on a dedicated-user model (§6.4).
5. The proposed versioning and exact-pin policy (§9.3).
6. The reproducible-build and GPL/readline licensing plan (§10).
7. The IX-B..IX-E gates and the hardware authorization boundary (§11).
8. The documentation status: these are architecture decisions, not product support claims.
9. That MAC Mobility remains native FRR behavior, with complete sequence processing and
   competing-advertisement resolution explicitly unqualified and assigned to IX-C/IX-D.
10. That EdgeOS retains exclusive tenant-bridge ownership and the veth-port preservation test is an
    IX-C implementation gate across member and address changes.
11. That the runtime-consumer contract is a static manifest/exact pin, not a plugin framework, and
    that versioned installation paths are not represented as simultaneous multi-version support.
12. That the existing `edgeos-vxlan` → `edgeos-vxlan-kmod` dependency line and the static
    `install.sh` semantics are unchanged.

Open items that are deliberately not decided here:

* the final `protocols evpn` leaf names and validation expressions (IX-C, after a template
  feasibility check on the emulated EdgeOS engine);
* the exact FRR daemon flags for logging, pathspace and namespace entry (IX-B/IX-C);
* the dedicated-user/capability variant (IX-B);
* the namespace-local firewall policy, if any (later milestone);
* the exact EVPN installer profile and release-candidate integration (IX-E);
* physical qualification topology and the use of a spare versus the production ER-X (IX-D,
  maintainer authorization required).

## 15. References

* [`../../AGENTS.md`](../../AGENTS.md) — repository engineering rules, evidence classes, safety and
  release boundaries.
* [`../architecture.md`](../architecture.md) — current static VXLAN layer model, endpoint rules and
  MTU.
* [`../interface-lifecycle.md`](../interface-lifecycle.md) — static reconciler lifecycle and EdgeOS
  commit limitations.
* [`../native-firewall.md`](../native-firewall.md) — static firewall ownership and underlay/overlay
  boundaries.
* [`../kernel-provenance.md`](../kernel-provenance.md) — kernel-module provenance and package build.
* [`../reproducible-builds.md`](../reproducible-builds.md) — canonical build contract and current
  reproducibility evidence.
* [`../research/evpn-kernel-capabilities.md`](../research/evpn-kernel-capabilities.md),
  [`../research/frr-mips-feasibility.md`](../research/frr-mips-feasibility.md),
  [`../research/frr-mips-stabilization.md`](../research/frr-mips-stabilization.md),
  [`../research/evpn-physical-erx.md`](../research/evpn-physical-erx.md) — EVPN/FRR research
  evidence.
* [`../research/mt7621-software-forwarding-optimization.md`](../research/mt7621-software-forwarding-optimization.md)
  — Phase VIII-B authorization correction and performance decision.
* [`evpn-configuration-model.md`](evpn-configuration-model.md) — proposed schema and complete
  examples.
* [`evpn-lifecycle.md`](evpn-lifecycle.md) — lifecycle, failure recovery and security/resource
  model.
