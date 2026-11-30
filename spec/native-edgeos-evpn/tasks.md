# Phase IX-C — native EdgeOS EVPN implementation

**Status:** implementation plan, 2026-11-30 (revision 2 after independent review).
**Baseline:** `origin/main` = `98e74d3c71a41e1bd00ca5f849d0160b8e237613`, merge of PR #23.
The accepted IX-B head `cdc6315deb0050de8de02b9683c82a74667f4e5e` is an ancestor.
**Baseline suite:** 447 checks, green.
**Branch:** `feat/native-edgeos-evpn`.
**Product version:** `0.4.0+edgeos3.0.1.e50`.
**Static dependency:** `edgeos-vxlan (= 0.3.1+edgeos3.0.1.e50)` — the current unreleased static
source version; the static package is not rebuilt or modified by IX-C.
**Runtime pin:** `edgeos-frr-runtime (= 10.7.1+edgeos3.0.1.e50-1)`, artifact SHA-256
`a88bc35189b5f34be7ce7028bcafa76e67297b0de0068b92fb2adafb8ab6d1de`.
**Platform profile:** `er-x-edgeos3.0.1-4.14.54-UBNT-mipsel`.

## 1. Scope and non-goals

Implement the optional `edgeos-evpn` package: native `protocols evpn` templates, complete
desired-state validation, generation-bound reconciliation in a dedicated network namespace,
FRR 10.7.1 configuration generation and coherent-MGMTd supervision through the frozen IX-B
consumer contract, read-only operational commands, and off-device integration tests.

Not implemented or claimed: L3VNI, IRB, type 5, multihoming, single-VXLAN-device, VLAN-to-VNI,
hardware VXLAN offload, IPv4 EVPN, a replacement vendor routing stack, hitless reconfiguration,
or physical/hardware qualification. No physical router access. No push, PR, merge, tag or release.

## 2. Decisions

1. **Separate Debian source tree.** `edgeos-evpn` lives in `packages/edgeos-evpn/` with its own
   `debian/` and build script. This is the smallest compatible change: it adds no third binary to
   the static source, does not alter `scripts/build-reproducible.sh`,
   `scripts/validate-build-metadata.py`, `release/release-policy.json`, `scripts/build-sbom.py`,
   `ci.yml` or `release.yml`, and does not create an artifact in the static build/CI path. The
   static package keeps its current version and payload. `edgeos-evpn` pins
   `edgeos-vxlan (= 0.3.1+edgeos3.0.1.e50)`; a coordinated release rebuild may update the pin.
2. **Bash + Perl, architecture-independent payload.** Bash 4.4 and the EdgeOS Perl are available
   (the static product already installs and relies on a Perl helper). `evpn-addr` is a small Perl
   helper using core modules only (`Socket`, `JSON::PP` for the `ip -j` reader); it does not alter
   `vyatta-vxlan-addr`.
3. **Single `end:` reconciler.** `templates/protocols/evpn/node.def` invokes one generation-based
   reconciler for the whole instance subtree. No leaf-level apply callbacks. Validation completes
   before the first mutation. The template execution/commit-ordering assumption is tested against
   the vendor engine only if an engine fixture is available; otherwise it is recorded as an
   `S`/`—` gate, not claimed.
4. **Runtime consumption is unchanged.** Production always resolves
   `/usr/lib/edgeos-frr/current`, parses its manifest as data, verifies version/profile and payload
   through `edgeos-frr-runtime-hold`, and starts `mgmtd` before `zebra`/`bgpd` with `-P 0`.
   No no-MGMTd fallback. Per the frozen consumer contract, `mgmtd` takes no `-f` and no
   `mgmtd.conf` is generated; per-daemon systemd units are replaced by one instance supervisor
   that owns the qualified daemon set. These are contract-driven deviations from the ADR's
   illustrative unit list, documented in the implementation record.
5. **Bridge-preservation gate is unresolved off-device.** The host-retained `vyatta-cfg` source
   tree (outside this repository) does not contain the vendor `interfaces bridge` apply
   implementation, and no EdgeOS rootfs or configuration-engine fixture is retained on this host.
   The gate is therefore BLOCKED. The reconciler refuses tenant **activation** unless a root-owned
   marker `/etc/edgeos-evpn/bridge-preservation.qualified` is valid. Marker schema:
   `schema=1`, `platform-profile=<exact profile>`, `evidence-class=H`, `result=pass`,
   `qualified-at=YYYY-MM-DD`, `record=<non-empty id>`. The file must be a regular non-symlink file
   owned by uid 0, not group/world writable. The package never creates it. An emulated-engine
   (`S`) result does not satisfy the production gate; a later maintainer decision may extend the
   policy explicitly. The gate blocks activation/start/refresh only; teardown, quiesce, disable,
   status and package removal remain available. Tests use a sandboxed marker and label the result
   simulated.
6. **Conservative, non-hitless reconciliation.** Identity changes (VTEP address, underlay parent)
   rebuild the owned namespace transport; VNI add/remove is per-VNI; MTU and tenant-bridge moves are
   in-place; neighbor/RD/RT/ASN changes restart **bgpd only** through the instance supervisor
   (SIGUSR1), leaving zebra/mgmtd and the FDB state in place; if the supervisor cannot perform the
   targeted restart, a controlled unit restart is used and documented. No hitless claim.
7. **Resource guard is a sampler, not a container.** PSS/RSS, MemAvailable, NAND, CPU and a bounded
   diagnostic log are sampled every 5 s. Stop conditions quiesce owned VXLAN ports and stop the EVPN
   instance only. On namespace loss the guard may perform a bounded last-known-good rebuild
   (`RECOVERY_ATTEMPTS=3`) through the restore path; it may not apply a new desired configuration.
   If a metric is unavailable the guard records the limitation; it does not claim enforcement.
8. **State files are atomic per file; network operations are not.** `mktemp` + `sync` + `rename`.
   Compensating rollback, not a transaction manager.
9. **Ownership is exact.** Namespace, macvlan, VNI bridges, VXLAN devices, veths, addresses, routes,
   FRR dirs/config and supervision state are inventoried. An object with a derived name is never
   adopted or deleted without a matching ownership record and kind/peer check. No global FDB flush,
   no broad `ip link delete type vxlan`, no EdgeOS bridge/route/firewall mutation.
10. **MAC Mobility is native FRR behavior.** No product knob; no claim of complete sequence
    processing or competing-advertisement qualification.

## 3. Files

| Area | Files (under `packages/edgeos-evpn/` unless noted) |
|---|---|
| Shared logic | `src/evpn-common.sh`, `src/evpn-addr` |
| Reconciler | `src/evpn-reconcile` |
| Supervision | `src/evpn-instance-run`, `src/evpn-watchdog`, `src/evpn-guard`, `src/evpn-service-precheck` |
| Op mode | `src/evpn-show`, `src/evpn-vtysh`, `templates-op/show/evpn/**` |
| Config templates | `templates/protocols/evpn/**` |
| Packaging | `debian/control`, `debian/edgeos-evpn.install`, `debian/edgeos-evpn.*`, `debian/changelog`, `debian/rules`, `debian/copyright`, `debian/compat`, `debian/source/format` |
| Units | `units/edgeos-evpn@.service`, `units/edgeos-evpn-guard@.service` |
| Build | `scripts/build-edgeos-evpn.sh`, `scripts/verify-edgeos-evpn-reproducible.sh` (top-level `scripts/`) |
| Tests | `test/unit-core.sh`, `test/unit-templates.sh`, `test/mock.sh`, `test/unit-package.sh`, `test/integration-netns.sh`, `test/package-fixture.sh`, `test/native-frr-adapter.sh`, `test/run.sh` |
| Docs | `docs/edgeos-evpn.md`, `docs/architecture/evpn-implementation.md`; index in `docs/README.md`; backlog/current-count updates |

The top-level `test/run.sh` adds the EVPN off-device suite; the total check count is updated in
`AGENTS.md` and the current status docs. No static test is removed or weakened.

## 4. IX-C1 — configuration and bridge attachment

1. Templates for `protocols evpn <instance>`: description, disable, vtep (underlay-interface,
   local-address, default-gateway), bgp (local-as, router-id, neighbor/remote-as,
   route-reflector-client, description), vni (mtu, route-distinguisher, route-target import/export,
   tenant bridge). Instance tag `^evpn[0-9]+$`; v1 requires **exactly one** instance and rejects a
   second before mutation. VNI 1–16777215; MTU 1280–8024.
2. Reconciler reads the working configuration through `my_cli_shell_api` (`EVPN_CLI_API` override
   for tests). API diagnostics fail closed. `existsEffective` is used only to identify the
   previously active subtree for removal/restoration, matching lifecycle §5.1 and the static
   helper's working-vs-effective distinction; a diagnostic is not "absent".
3. Complete desired-state validation before mutation:
   * instance count/name/derived-name length (every derived name ≤ 15 bytes);
   * ASN 1–4294967294; nonzero dotted-quad router ID (identifier only);
   * VTEP/neighbor/gateway global IPv6, no link-local/multicast/loopback/unspecified/IPv4-mapped;
     prefix validity; `/128` requires a gateway or on-link route; `/127` accepted with a
     documented operational reason;
   * VTEP address unowned in the default namespace and no duplicate address/route conflict;
   * underlay parent exists, is a physical/VLAN/device kind, is not a bridge/VXLAN/veth/macvlan,
     is not a bridge port (a VLAN SVI over `switch0` is allowed and its lower device is recorded);
   * gateway on-link through the macvlan connected route (kernel route installation is the final
     check; a non-on-link gateway fails closed);
   * neighbor uniqueness, no local VTEP, no multicast/loopback/unspecified;
   * VNI uniqueness, RD uniqueness, RT syntax and at least one import and export, duplicate tenant
     attachment, tenant bridge exists and is EdgeOS-owned, underlay/tenant separation;
   * tenant bridge effective MTU (configured or 1500) ≤ VNI MTU ≤ platform MTU; platform MTU comes
     from `ubnt-hal getMtu`; if `ubnt-hal` is unavailable the reconciler fails closed unless the
     test-only `EVPN_MTU_LIMIT` is set;
   * runtime identity/version/profile/build identity, kernel capabilities (`vxlan`, netns, bridge,
     veth, `ip -j`), memory/NAND floors, cross-instance and derived-name collisions.
4. Bridge gate: fail closed for activation unless the marker in §2.5 is valid; status reports
   `bridge-preservation=unqualified` and the activation block. Teardown remains available.

## 5. IX-C2 — reconciliation, ownership, authorization

1. Canonical desired file and SHA-256 generation over schema, instance, normalized subtree,
   runtime package version **and build identity/payload digest**, platform profile and package
   version. Same inputs → same generation.
2. State: `state`, `auth`, `watchdog.state`, `heartbeat`, `current-generation`, `desired`,
   `inventory`, `last-good/`. Creation order: lock → auth → watchdog → namespace →
   macvlan/address/gateway → per-VNI bridge/VXLAN/veth/attachment → FRR config → service →
   verify → commit/last-good. Deletion order: stop service/guard → remove exact host veth from
   tenant bridge → delete namespace → remove runtime state → revoke.
3. Authorization: per-instance `flock`; auth record with operation, generation, deadline
   (`RECONCILE_DEADLINE=120 s`), hard stop (`+30 s`), watchdog PID/start, stale interval 60 s;
   `auth_require` checks lock held, auth active, generation match, time, watchdog identity and
   fresh generation-bound heartbeat before/after lock acquisition, before every destructive step
   and before the final commit. Watchdog restores last-good or quiesces after expiry/crash,
   revokes the generation, and remains effective after the forward deadline. Restore/quiesce never
   require forward authorization. Constants from lifecycle §3.3 are restated in `evpn-common.sh`.
4. Failure ladder: compensate current generation → restore last-good → quiesce → `failed`.
   No global cleanup. Positive restore verification. A committed generation with missing owned
   objects is repaired; an interrupted/uncommitted generation is removed and then last-good is
   restored. Unknown derived-name objects abort.
5. Idempotent reapply verifies inventory and repairs only owned objects. Controlled rebuild for
   identity changes. VNI removal does not touch other VNIs; disable keeps EdgeOS configuration and
   tenant bridges. A tenant-bridge move uses the exact veth host end and restores the old master on
   failure.
6. Namespace commands use target-compatible syntax: `ip netns`, `ip -n`, `ip -j -d link`,
   `ip -j addr`, `ip route`, `bridge link`, sysfs. VXLAN device `nolearning`; learning off on the
   **VXLAN bridge port only**; tenant veth learning stays on. Dynamic FDB remains zebra-owned.

## 6. IX-C3 — FRR lifecycle

1. `bgpd.conf` mapping exactly as the accepted configuration model: ASN, router-id,
   `no bgp default ipv4-unicast`, `no bgp ebgp-requires-policy`, log-neighbor-changes, IPv6
   neighbors with `update-source <VTEP>`, EVPN AF, `advertise-all-vni`, activate, optional RR
   client, per-VNI `rd`/`route-target import|export`. No unsupported syntax, no unicast AF, no
   policy knobs, no MAC Mobility knob. `zebra.conf` minimal. Empty `vtysh.conf`/`frr.conf` under
   `$C/$instance/`. No `mgmtd.conf` (contract §4).
2. Validate generated config with `bgpd -C` and `zebra -C` before activation. Files are private
   (`0750` dirs, `0440` config).
3. `evpn-instance-run` starts `mgmtd` then `zebra` then `bgpd` inside the owned namespace via the
   hold-helper environment; readiness distinguishes runtime, namespace, mgmtd, backend
   registration, zebra, bgpd, BGP and VNI state. A down remote BGP peer is `degraded`, not a local
   failure; it does not trigger restart loops. Bounded restart/backoff, stop ordering, SIGTERM
   handling and a bounded diagnostic log. On readiness it starts the guard unit (or the isolated
   test guard); SIGUSR1 triggers a bgpd-only restart after config revalidation.
4. `edgeos-evpn@.service` uses `ExecStartPre` state/generation/namespace check, the hold helper as
   the foreground parent, `TimeoutStopSec=30`, bounded `Restart`/`StartLimit`, journal logging and
   the systemd-232 hardening directives present in the capability record
   (`NoNewPrivileges=`, `PrivateTmp=`, `ProtectSystem=`, `ProtectHome=`). No
   `NetworkNamespacePath=`. `edgeos-evpn-guard@.service` is `PartOf=edgeos-evpn@%i.service`,
   `After=` the instance, `Restart=on-failure`, and is started by the instance supervisor after
   local readiness. Neither unit is enabled by installation.
5. Op mode wrapper validates instance and fixed command, enters the owned namespace with the
   private runtime, and never accepts arbitrary CLI fragments. Status output includes runtime
   identity, desired/observed, namespace, BGP, VNI, MAC/FDB, resources, reconciliation and
   diagnostics. Read-only paths take no mutation lock.

## 7. IX-C4 — packaging and qualification

1. `edgeos-evpn` Architecture `all`, version `0.4.0+edgeos3.0.1.e50`, exact dependencies on
   `edgeos-vxlan (= 0.3.1+edgeos3.0.1.e50)` and
   `edgeos-frr-runtime (= 10.7.1+edgeos3.0.1.e50-1)`, plus `vyatta-cfg-system`, `perl`,
   `iproute2`, `procps`, `util-linux`, `systemd`, `coreutils`. The static package gains no new
   dependency; no generic FRR service is enabled.
2. Installation is inert: no namespace, daemon, unit enable or FRR service. `preinst upgrade`
   records and stops an active instance; `postinst` reloads units and refreshes only an already
   configured instance that was running; `prerm remove` refuses while `protocols evpn` exists in
   the effective/startup configuration or a live owned namespace/device is present (a stale `/run`
   file alone does not block removal); `postrm purge` removes only EVPN state and the gate file.
   Runtime hold/lifecycle locks are preserved; the IX-B refused-removal state is not bypassed.
   A runtime upgrade requires the documented two-phase sequence: stop EVPN → upgrade/reinstall
   runtime → upgrade/refresh EVPN; the exact runtime pin forces a coordinated EVPN rebuild.
3. Tests: unit/grammar/validation/generation; mocked EdgeOS API and kernel lifecycle; auth,
   stale-generation, expiry, watchdog restore, compensation, concurrency; namespace integration
   with two and three VTEPs, external RR, multiple L2VNIs, RT/VNI isolation, IPv6-only underlay,
   actual tenant traffic, type 2/3 evidence, withdrawal and competing-MAC behavior; failure
   injection at each listed boundary; default-namespace canaries; static VXLAN
   coexistence/regression; disabled/unconfigured instance starts no daemon/namespace; package
   fixture and metadata; two clean package builds with digest comparison.
4. Evidence classes use `AGENTS.md` §3 exactly: `I`, `A`, `S`, `N`, `N6`, `N6-R`, `N6-R-P`, `H`,
   `L`, `—`. The native-reference FRR fixture is an isolated `N6-R` test double, not `H` and not a
   packaged-MIPS dataplane result. Target dpkg four-package/MIPS execution without a retained
   rootfs is `—`/BLOCKED, not PASS. Systemd-232 unit execution is `—` unless the isolated
   target-compatible fixture actually runs it; static unit syntax checks are `A`.
5. Docs: user guide with actual schema, two/three-site and RR examples, ops, lifecycle, failure
   recovery, coexistence, security boundaries, unsupported features, installation/removal
   constraints, qualification limits and an IX-D hardware proposal.

## 8. Verification gates per commit

1. `bash test/run.sh` green; new checks counted and the current count updated in `AGENTS.md`,
   `README.md` and the current status docs.
2. `shellcheck` on new shell scripts; `perl -c` on the new helper; `git diff --check`.
3. Mock suite for the changed behavior, including negative authorization and validation controls.
4. Namespace integration for C2/C3 dataplane changes when privileges are available; otherwise
   report BLOCKED. The EdgeOS bridge-reconciliation test is a required IX-D gate and remains
   BLOCKED off-device; the emulated-engine template check is `—` without a fixture.
5. `/review` on the final diff; `/prop-test` on generation/auth/state helpers where useful.
6. Package build + metadata fixture; static package payload comparison; two clean builds.
7. Final diff review: only intended files, no scratch artifacts, no secrets/production data,
   `crane.txt` and unrelated host resources preserved (they remain untracked/outside the diff).

## 9. Commit sequence

1. `spec: plan native EdgeOS EVPN implementation`
2. `feat(evpn): add configuration templates, validation and desired state`
3. `feat(evpn): add generation-bound namespace reconciliation and recovery`
4. `feat(evpn): add FRR generation, supervision, guard and operational commands`
5. `feat(evpn): package the optional EVPN application`
6. `test(evpn): add unit, mock, failure-injection and namespace integration coverage`
7. `docs(evpn): document the application, limits and qualification handoff`
