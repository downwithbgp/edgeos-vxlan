# Native EdgeOS EVPN product — Phase IX-C implementation record

**Status:** implemented and off-device qualified in the documented scope, 2026-12-01.
This is not a physical/hardware qualification and not a release candidate.
**Baseline:** `origin/main` `98e74d3c71a41e1bd00ca5f849d0160b8e237613`; accepted IX-B head
`cdc6315deb0050de8de02b9683c82a74667f4e5e` is an ancestor.
**Branch:** `feat/native-edgeos-evpn`.
**Product package:** `edgeos-evpn` `0.5.3+edgeos3.0.1.e50`, Architecture `all`.
**Runtime:** `edgeos-frr-runtime` `10.7.1+edgeos3.0.1.e50-1`, artifact SHA-256
`a88bc35189b5f34be7ce7028bcafa76e67297b0de0068b92fb2adafb8ab6d1de`.
**Static dependency:** `edgeos-vxlan (= 0.3.1+edgeos3.0.1.e50)`; the static source and payload are
unchanged.
**Evidence convention:** `I`, `A`, `S`, `N`, `N6`, `N6-R`, `N6-R-P`, `H`, `L`, `—` as defined in
`AGENTS.md` §3. The native reference FRR build is an `N6-R` test double; it is not the packaged
MIPS runtime and not hardware.

## 1. Delivered implementation

`packages/edgeos-evpn/` is an independent Debian source subtree containing:

* `protocols evpn <instance>` configuration templates;
* a Perl validation/canonicalisation/iproute2-JSON helper (`evpn-addr`, core modules only);
* a generation-bound reconciler (`evpn-reconcile`) with per-instance lock, authorization,
  independent watchdog, ownership inventory, last-known-good restore/quiesce and compensation;
* a coherent-MGMTd FRR supervisor (`evpn-instance-run`), watchdog, guard, service pre-check and
  fixed operational wrappers (`evpn-show`, `evpn-vtysh`);
* systemd units for the instance and guard;
* read-only `show evpn` operational templates;
* Debian packaging and maintainer scripts;
* a standalone reproducible build script (`scripts/build-edgeos-evpn.sh`);
* an off-device unit/package suite and Docker/native-reference namespace integration tests.

The existing static VXLAN package source, templates, installer, canonical build, CI and release
workflows are untouched. EVPN is an additive optional package.

## 2. Package and dependency contract

| Item | Value |
|---|---|
| Package | `edgeos-evpn` |
| Version | `0.5.3+edgeos3.0.1.e50` |
| Architecture | `all` |
| Depends | `edgeos-vxlan (= 0.3.1+edgeos3.0.1.e50)`, `edgeos-frr-runtime (= 10.7.1+edgeos3.0.1.e50-1)`, `vyatta-cfg-system`, `perl`, `iproute2`, `procps`, `util-linux`, `systemd`, `coreutils` |
| Compressed size | 51,570 bytes |
| Installed size | 277 KiB |
| SHA-256 | `30d18a005d3a1bfbafc97976ac9e4b582b44ed59bf853d585acdae57c76042ec` |

The EVPN package is a separate source subtree so the static canonical build, its metadata validator,
SBOM/release policy and publication workflows are not changed by IX-C. The exact static pin is the
current unreleased 0.3.1 source version; a coordinated release can update it without changing static
payload. The exact runtime pin is intentional.

`preinst upgrade` records and stops an active instance; `postinst configure` reloads units and
refreshes only an instance that was running, never an unconfigured one; `prerm remove` refuses while
`protocols evpn` is configured or a live EVPN namespace exists (a stale `/run` file alone does not
block); `postrm` clears runtime state and, on purge, the gate record. Removing the runtime remains
refused by Debian while `edgeos-evpn` is installed, and the runtime hold/lifecycle locks are not
bypassed. A runtime upgrade requires: stop EVPN → upgrade/reinstall runtime → upgrade/refresh EVPN.

## 3. Configuration and validation

The implemented tree is the accepted IX-A schema: instance description/disable, `vtep`
(underlay-interface, local-address, default-gateway), `bgp` (local-as, router-id, neighbor with
remote-as/route-reflector-client/description), `vni` (mtu, route-distinguisher, route-target
import/export, tenant bridge). v1 accepts exactly one instance and rejects a second. RD/RT are
explicit; no ASN:VNI auto-derivation, L3VNI, IRB, type 5, multihoming, SVD or IPv4 EVPN knob exists.

Validation is complete and fail-closed before mutation: instance/name/derived-name lengths; ASN and
router ID; global IPv6 VTEP/neighbor/gateway classes and prefix rules; VTEP address unowned in the
default namespace; underlay kind (physical/VLAN, not bridge/VXLAN/veth/macvlan) and bridge-port
separation; on-link gateway; neighbor/VNI/RD uniqueness; RT syntax and at least one per direction;
tenant bridge existence/MTU against VNI and platform MTU; underlay MTU plus VXLAN/IPv6 overhead;
runtime version/profile/build identity; memory/NAND floors; cross-instance/derived-name collisions.
The configuration API is read as data; an API diagnostic is not "absent". `existsEffective` is used
only to identify the previously active subtree for removal.

The tenant-bridge preservation gate is a separate activation prerequisite: a root-owned
`/etc/edgeos-evpn/bridge-preservation.qualified` schema-2 record must exist and validate. It binds
the platform profile, firmware identity, kernel release/build, bridge-engine digest, config-engine
versions, qualification procedure and a SHA-256 evidence file under `/etc/edgeos-evpn/evidence`.
The validator compares those values with the live target and the compiled baseline; schema 1,
malformed/duplicate/unknown fields, mismatches, traversal, symlinks and unsafe ownership/modes are
rejected. The package never creates the record or evidence file; purge preserves the evidence
directory. The gate blocks activation/start/refresh only; teardown, quiesce, disable, status and
removal remain available. This is because no retained EdgeOS rootfs or vendor `interfaces bridge`
apply implementation was available to establish the assumption off-device; the physical record
remains `BLOCKED` for IX-D1.

## 4. Desired state, generation and mutation authorization

The canonical desired file and SHA-256 generation cover schema, instance, normalized subtree,
runtime package version and build identity/payload digest, platform profile and product package
version. Same inputs produce the same generation.

Runtime state under `/run/edgeos-evpn/<instance>` is ephemeral: state, authorization, watchdog,
heartbeat, current generation, inventory, last-known-good, generated FRR config, readiness, health
and diagnostics. Individual files are replaced atomically (temporary file, `sync`, `rename`); this
does not make network operations atomic.

Every forward operation takes a per-instance `flock`, creates a generation-bound authorization and
an independent watchdog, and re-checks authorization before/after lock acquisition, before every
destructive step and before commit. The checks cover lock held, auth active, generation match,
deadline and hard stop, live watchdog PID/start identity, fresh heartbeat mtime and heartbeat
generation. The watchdog is effective after the forward deadline: it restores the last-known-good
generation or quiesces owned VXLAN ports, revokes the generation and cannot apply a new desired
configuration. A committed generation with missing owned objects is repaired; an interrupted
uncommitted generation is removed and last-good restored. Unknown derived-name objects abort.

Ownership is exact: namespace inode, macvlan, VNI bridge, VXLAN device, veth peer/namespace/master,
addresses, routes, FRR configuration and supervision state are inventoried. EVPN creates only its
namespace objects and the exact tenant veth host ends in the default namespace. It never deletes or
flushes an EdgeOS bridge, its other ports, default-namespace routes, static VXLAN devices or global
FDB state. The VTEP-derived deterministic macvlan MAC is unique per VTEP, avoiding duplicate MACs
when several VTEPs share an instance name and underlay name; an existing macvlan MAC is corrected
within the mutation boundary.

## 5. Namespace and dataplane lifecycle

Creation order: state/lock → authorization/watchdog → namespace → underlay macvlan/address/gateway
→ per-VNI bridge/VXLAN (`nolearning`)/veth/bridge membership → generated FRR config → service →
verify → last-good. Deletion order: stop service/guard → remove the exact host veth from the
tenant bridge → delete the namespace → remove generated state → revoke. VXLAN bridge-port learning
is off; tenant-veth learning remains on; zebra owns dynamic FDB state. No remote FDB entry is
manually populated.

Supported changes: initial apply; idempotent reapply/repair; VNI addition/removal; MTU and tenant
bridge changes in place; neighbor/RD/RT/ASN changes through a bgpd-only restart (SIGUSR1) with a
supervised fallback; identity changes (VTEP/underlay) through a controlled rebuild. A controlled
restart is not claimed hitless. Disable stops the instance and removes owned resources while
keeping EdgeOS configuration and tenant bridges.

## 6. FRR 10.7.1 consumption and generated configuration

The production path resolves `/usr/lib/edgeos-frr/current`, parses the manifest as data, requires
format 1, the exact version/profile and payload/build identity, and starts the instance only through
`edgeos-frr-runtime-hold`. The helper holds the global/instance lifecycle locks, verifies the
payload and exports the private paths. The daemon set is `mgmtd` → `zebra` → `bgpd` with `-P 0`; no
no-MGMTd fallback. `mgmtd` takes no `-f` and no `mgmtd.conf` is generated. One instance supervisor
owns the qualified daemon set; per-daemon units are not used. This follows the frozen IX-B consumer
contract, which is authoritative over illustrative ADR unit lists.

Generated `bgpd.conf` maps ASN, router-id, `no bgp default ipv4-unicast`,
`no bgp ebgp-requires-policy`, log-neighbor-changes, IPv6 neighbors, `advertise-all-vni`, EVPN AF,
optional RR-client, and per-VNI RD/RT. Two implementation clarifications were required by actual
FRR 10.7.1 behavior and the qualified research config:

1. **`update-source evpn0-u` (the VTEP interface)** is generated instead of an IPv6 literal. The
   macvlan carries only the local VTEP address, so the interface form selects the same source. The
   qualified Phase VI research configs use the interface form.
2. **No auxiliary IPv6 unicast AF is generated.** The EVPN address family alone is sufficient for
   operational BGP sessions: a native FRR 10.7.1 reference with an EVPN-only config establishes the
   session and exchanges EVPN type 2/type 3 routes, and the qualified research configs are
   EVPN-only. The earlier empty IPv6 unicast AF was unnecessary and has been removed, so the
   product never negotiates, receives or advertises IPv6 unicast routes.

`bgpd -C` still triggers the `bgp_keepalives_off()` assertion in the tested native build when it
parses a neighbor activation, including the EVPN activation; this is a nondeterministic dry-run
parser artifact, not an operational requirement. The implementation therefore accepts a full
`bgpd -C` success, or, only for the known assertion signature, a reduced syntax check (neighbor
activate/RR-client lines removed) followed by the supervised daemon start as the final activation
gate. `zebra -C` remains a full check. The two-site and three-site/RR reference labs assert that the
generated config, the negotiated capabilities, the IPv6-unicast summary and the namespace IPv6
table contain no IPv6 unicast BGP state.

The generated configuration is private (0750 directory, 0440 files) and validated before activation
where the runtime supports it. Readiness distinguishes runtime, namespace, mgmtd, zebra backend
registration, zebra, bgpd, configured VNIs and BGP peers. A remote peer that is down is `degraded`,
not a local failure and not a restart trigger.

## 7. Supervision, guard and operational commands

The instance unit uses the hold helper as the foreground parent, a state/generation/namespace/
gate pre-check, bounded restart/`StartLimit`, `TimeoutStopSec=30`, journal logging and the
systemd-232 hardening directives present in the capability record (`NoNewPrivileges=`,
`PrivateTmp=`, `ProtectSystem=`, `ProtectHome=`); no `NetworkNamespacePath=` is assumed. The
supervisor restarts a failed daemon with bounded backoff, restarts bgpd only on SIGUSR1, refreshes
readiness on SIGUSR2 and stops daemons in order. The guard is `PartOf` the instance, samples
PSS/RSS/MemAvailable/NAND/CPU/log growth every 5 s, marks `degraded`/`running`, quiesces owned
VXLAN ports on a stop threshold, and may perform a bounded last-known-good restore (3 attempts) on
namespace/device loss; it never applies new configuration. It is a sampler, not a cgroup memory
container.

`show evpn status|vni|mac|bgp summary|routes|resources|reconciliation` are read-only. They validate
the instance, enter the owned namespace with the private runtime and issue fixed vtysh commands;
no arbitrary shell or vtysh fragment is accepted. They report the bridge-gate state so an
unqualified activation is visible.

## 8. Qualification evidence

| Test | Result | Evidence |
|---|---|---|
| Off-device suite | **PASS** 598 checks (447 static + 151 EVPN) | `test/run.sh`, `packages/edgeos-evpn/test/run.sh` |
| Package build/metadata/confinement | **PASS** | `unit-package.sh` 38 checks; package SHA `30d18a00…` |
| Two clean builds | **PASS** byte-identical | `package-and-reproducibility.txt` |
| Two-site native-reference EVPN | **PASS** 19/19 | `two-site-integration.txt` |
| Three-site + external RR | **PASS** 31/31 | `three-site-rr-integration.txt` |
| Type 2 MAC/MAC-IP and type 3 IMET | **PASS** (N6-R) | remote MACs, `flood: HER`, `extern_learn` FDB |
| Tenant IPv6 forwarding | **PASS** (N6-R) A↔B, A↔C, B↔C | ping 0% loss |
| Explicit RD/RT | **PASS** configuration/live RT 65010:5001 | generated config, routes |
| IPv6-only underlay/BGP | **PASS** (N6-R) no IPv4 transport used | topology |
| Multiple L2VNI isolation, removal and reintroduction | **PASS** 42/42 in three independent fresh environments: isolation, withdrawal, fresh-VTEP recovery, individual VNI-5002 removal with VNI 5001 retained and forwarding, idempotent reapply, VNI reintroduction | `multi-vni-isolation.txt` |
| Failure injection | **PASS** 23/23: namespace/partial-veth/VXLAN/bridge/rollback/VIII-B/namespace-disappearance/foreign-namespace/external-bridge/runtime/package-marker/disable/zebra/MGMTd/bgpd/watchdog-expiry/controller-kill/stale-takeover/restart-exhaustion/supervisor-loss/concurrent-apply | `fault-injection-matrix.txt` |
| Static VXLAN regression/coexistence | **PASS** no static diff; 447 static checks green | `failure-injection-and-coexistence.txt` |
| Packaged-MIPS runtime dataplane | **— / BLOCKED** no retained target rootfs; QEMU netlink limitation retained | qualification summary |
| Four-package target dpkg transaction | **— / BLOCKED** no target rootfs | qualification summary |
| Service unit static / systemd-232 execution | **PASS static, NOT EXECUTED target** systemd-analyze verify on the fixed units (host systemd 255); target 232/boot is IX-D | `service-lifecycle.txt` |
| Tenant-bridge preservation | **BLOCKED** | gate marker; IX-D |
| Physical install/upgrade/reboot/resource | **— / NOT EXECUTED** IX-D, not authorized | qualification summary |

Resource accounting: EVPN 51,254 bytes/277 KiB installed; runtime 5,051,256 bytes/17,632 KiB;
exact static v0.3.1 36,276+32,438 bytes/182+79 KiB; combined about 4.93 MiB compressed and
17.7 MiB installed. Native-reference container RSS is not an ER-X resource result. The provisional
guard thresholds are monitoring/termination guards, not hard memory containment.

## 9. Static VXLAN coexistence

`git diff --stat origin/main -- src templates/interfaces debian install.sh
scripts/build-reproducible.sh .github/workflows release` is empty. EVPN is a separate source tree
with its own package version; the static package gains no FRR/EVPN dependency, no template change,
no installer change and no CI/release change. The static 447-check suite remains green. The EVPN
package removal path only touches EVPN configuration/live namespaces and never deletes static
VXLAN interfaces or EdgeOS bridges.

## 10. Security and privilege limitations

The qualified runtime baseline is root inside the network namespace; this is a forwarding-state
ownership boundary, not a process/filesystem security sandbox. No least-privilege claim is made.
BGP/179 and VXLAN/4789 listen only inside the owned namespace and are reachable from the underlay
segment; there is no BGP authentication, VXLAN authentication or namespace firewall in v1. FRR VTY
is a private Unix socket; no TCP VTY; generated config is 0440 and state directories are 0750. A
root operator can enter the namespace directly and bypass the wrapper. EdgeOS firewall/HNAT
coverage of namespace and bridge-forwarded traffic is path-dependent; the underlay/tenant segments
must be trusted or externally filtered. The package adds no setuid, file capability or unrestricted
sudo configuration. The dedicated-user/capability variant remains an IX-D gate.

## 11. Remaining gates and IX-D proposal

1. **Bridge-preservation gate (blocking activation):** on the physical ER-X, attach `e0t5001` to
   `br5001`, then change the bridge address, add and remove another member, and commit unrelated
   configuration. Confirm the veth remains attached and the VNI path stays up; record the exact
   firmware, commands and result. If it fails, the activation path remains blocked and an
   architecture correction is required; do not add periodic reattachment or transfer bridge
   ownership.
2. Install the four packages from the candidate artifacts; verify the exact runtime/dependency
   resolution, inert unconfigured install, configured start, disable/removal refusal, and the
   runtime-upgrade two-phase sequence.
3. Execute a configured instance under systemd 232 and verify start ordering, journal logging,
   restart limits, stop ordering and no surviving daemons.
4. Validate `ip netns exec`, netlink/VXLAN/FDB behavior, tenant forwarding, type 2/3, multiple
   VTEPs, withdrawal, competing MAC behavior and multiple L2VNIs on the target kernel.
5. Measure PSS/RSS, MemAvailable, NAND, CPU, log growth, startup/recovery time and the nominal
   256 MiB target; record what the kernel cannot enforce.
6. Test reboot reconstruction from `config.boot`, package upgrade/downgrade, interrupted package
   transaction and the IX-B refused-removal state.
7. Keep the underlay/tenant exposure and no-namespace-firewall limitations explicit; qualify the
   dedicated-FRR-user/capability variant or retain the root-in-namespace limitation.

No IX-D action was taken. The physical router was not accessed.

## 12. Branch and commits

The implementation is on `feat/native-edgeos-evpn`. Commits are local only; nothing was pushed,
merged, tagged or published. The final HEAD and working-tree status are reported with the handoff.
