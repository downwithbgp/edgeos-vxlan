# IPv6 engineering backlog

**Status:** repository-local engineering proposals. No remote GitHub issue has been created.
**Scope:** work needed to broaden the validated IPv6 surface of `edgeos-vxlan` beyond the current
documented scope. These are not documentation merge blockers unless a future document turns one of
them into a supported claim.

The current support statement is in [`address-family-support-matrix.md`](address-family-support-matrix.md).
The point-in-time audit that identified these gaps is
[`audit/2026-11-documentation-audit.md`](audit/2026-11-documentation-audit.md).

## Classification

| Class | Meaning |
|---|---|
| **Documentation merge blocker** | A claim in the current docs is wrong or unsupported and must be fixed before merge. |
| **Engineering priority** | A real capability or validation gap; the docs may merge while the gap is stated honestly. |
| **Future opportunity** | Useful work that does not gate the current documentation. |

At this review, **no open documentation merge blocker remains**. The entries below are engineering
priorities or future opportunities. The documentation explicitly does not claim their acceptance
criteria as met.

## IPv4 dependency audit (2026-11-27)

The repository-wide inventory is in [`ipv4-dependency-inventory.md`](ipv4-dependency-inventory.md).
Its findings map to ENG-IPV6-01 (installer/acquisition), ENG-IPV6-02 (management), ENG-IPV6-03
(CI/test execution), ENG-IPV6-06 (endpoint validation) and ENG-IPV6-08 (firewall state capture).
The audit also fixed the incidental CI dependency on unrelated third-party APT repositories; it did
not change product runtime semantics, installer behavior or release assets.

## Priority summary

| ID | Item | Priority | Gates a current claim? |
|---|---|---|---|
| ENG-IPV6-01 | IPv6-only installation and package acquisition | P0 | No, provided the limitation remains stated |
| ENG-IPV6-02 | IPv6-only router management | P0 | No, provided the limitation remains stated |
| ENG-IPV6-03 | Native IPv6-only CI and test execution | P0 | No, but it gates regression confidence |
| ENG-IPV6-04 | IPv6-underlay bridged Ethernet dataplane validation | P0 | No, provided bridged dataplane is not claimed |
| ENG-IPV6-05 | Remaining address-family hardware qualification | P0 | No, provided the matrix gaps remain explicit |
| ENG-IPV6-06 | Consistent IPv4 and IPv6 endpoint validation | P1 | No, the asymmetry is documented |
| ENG-IPV6-07 | External VTEP qualification over real routed networks | P1 | No, external acceptance is not claimed |
| ENG-IPV6-08 | Family-selective firewall state capture | P1 | No, provided the current limitation remains stated |
| ENG-IPV6-09 | Routed-underlay PMTUD and ICMPv6 Packet Too Big qualification | P1 | No, provided the routed/bridged PMTUD limitation remains stated; research complete, 4.14/ER-X qualification outstanding |
| ENG-IPV6-10 | Modern iproute2 JSON diagnostic tolerance | P2 | No, provided the supported-platform boundary remains stated |
| ENG-IPV6-11 | Trusted release-candidate IPv6 qualification integration | P0 | **No — main-branch candidate qualified (`239d59f`); publication remains disabled** |
| ENG-IPV6-12 | Native/isolated FRR EVPN port and EdgeOS coexistence | P1 | No, off-device implementation complete (PR #24); physical IX-D gates and the bridge qualification record remain |
| ENG-IPV6-13 | EVPN individual VNI removal and last-good compensation | P1 | **No — two-VNI removal apply fails; site A loses VNI 5001; last-good tenant-bridge validation rejects the removed config** |
| ENG-IPV6-14 | EVPN target systemd-232, boot reconstruction and four-package transaction | P1 | No — static unit verification passed; target execution remains IX-D D2/D4 |

---

## ENG-IPV6-01: IPv6-only installation and package acquisition

**Problem.** `install.sh` downloads release assets over HTTPS to GitHub and therefore depends on DNS
and on an IPv6-reachable HTTPS endpoint. No IPv6-only acquisition test exists. The package files
themselves can be installed offline with `dpkg`, but that path is not documented as a tested
IPv6-only procedure. The 2026-11-27 audit observed no AAAA records for the GitHub release endpoints
in one environment; this is a point-in-time external-service observation, not a permanent or
universal claim. Re-check the endpoints at release time and provide a mirror or offline procedure
rather than assuming the result.

**Technical significance.** A deployment that has no IPv4 connectivity cannot use the network
installer unless DNS, HTTPS, and every redirect are reachable over IPv6. This is separate from the
VXLAN dataplane, which has been validated with IPv6 only.

**Proposed validation methodology.**

1. Build an IPv4-free test network with an IPv6-only DNS resolver and an HTTPS mirror that serves the
   release assets.
2. Run `install.sh --check` and the install path from the router with no IPv4 address and no IPv4
   default route.
3. Record DNS resolution, TLS connection, redirect handling, checksum verification, and `dpkg`
   transaction.
4. Separately test the offline path: copy both `.deb` files and `SHA256SUMS` over an IPv6-only
   transfer, verify hashes, and install with `dpkg`.
5. Test the failure mode when only an IPv4 route exists, so the error is explicit.

**Dependencies.** IPv6-only test network; DNS with AAAA records; HTTPS mirror or upstream endpoint
with IPv6 reachability; release artifacts; no change to package payload unless the installer needs a
fallback or an offline mode.

**Acceptance criteria.**

* A supported router with no IPv4 address or route completes `install.sh --check` and the package
  installation over IPv6 only.
* Both package hashes verify against the pinned values.
* The offline pre-staged `dpkg` path is documented and passes the same verification.
* A deliberate IPv4-only environment produces an explicit, documented failure rather than a partial
  install.
* The README states the tested acquisition modes and their prerequisites.

---

## ENG-IPV6-02: IPv6-only router management

**Problem.** The project validates the VXLAN dataplane, not the router's management plane. No
hardware run has removed IPv4 management addresses and verified SSH, DNS, NTP, logging, monitoring
and recovery over IPv6 only.

**Technical significance.** Operators need an independent management path that does not depend on
the tunnel. An IPv6-only dataplane is not an IPv6-only operational deployment if management still
requires IPv4.

**Proposed validation methodology.**

1. On a lab router, configure an IPv6-only management VLAN or physical interface, SSH, DNS, NTP and
   a monitoring endpoint over IPv6.
2. Remove IPv4 addresses and IPv4 default routes from the management path, retaining a console.
3. Verify SSH, configuration commit, monitoring, logging, and a reboot.
4. Test recovery from a failed commit and from a lost management address using the console.
5. Record which EdgeOS services still require IPv4 or a dual-stack dependency.

**Dependencies.** Lab router with console; IPv6-only management network; external IPv6 DNS/NTP/
monitoring endpoints; documented recovery procedure.

**Acceptance criteria.**

* SSH and configuration commits work over IPv6 only.
* DNS, NTP, logging and monitoring work over IPv6 only, or each residual IPv4 dependency is listed.
* A reboot restores the IPv6 management path without manual intervention.
* The console recovery procedure is documented and exercised.
* The README/deployment guide clearly states the validated management scope.

---

## ENG-IPV6-03: Native IPv6-only CI and test execution

**Problem.** The CI workflow runs on GitHub-hosted Ubuntu and the original tests configure both
address families on the same interfaces. There was no job that establishes an isolated IPv6-only
workload and proves the dataplane, helpers and qualification assertions work without usable IPv4
connectivity.

**Technical significance.** Without an IPv4-free execution environment, an implicit IPv4 dependency
can enter the test fixtures or CI wiring. The dataplane tests alone do not prove an IPv6-only
environment, and a successful IPv6 ping is not sufficient evidence.

**Proposed validation methodology.**

1. Provide a self-hosted runner or a container/network-namespace job with IPv4 disabled.
2. Pre-bake or mirror build dependencies so `apt` and the package build do not need IPv4.
3. Run `bash test/run.sh`, the namespace dataplane test, and the installer acquisition test with only
   IPv6 connectivity.
4. Add a negative check that fails if a test or script introduces an IPv4-only dependency.
5. Keep the existing dual-stack coverage; do not replace IPv4 regression tests with the IPv6-only
   job.

**Dependencies.** IPv6-only runner or network namespace; IPv6 package mirror or pre-baked image;
GitHub Actions policy/approval; CI secrets must not be committed.

### Current state (2026-11-27)

**Level B implemented at the Linux network-namespace evidence class.**

* `test/ipv6-only-netns.sh` builds a deterministic topology with two independent VTEPs, a routed
  IPv6 underlay through a transit namespace, separate VNIs, host endpoints, explicit MTUs and
  negative controls. See [`ipv6-only-qualification.md`](ipv6-only-qualification.md).
* `test/lib/ipv6-isolation.sh` implements the Level B assertions: no global IPv4 addresses, no
  IPv4 routes (including policy tables), default IPv4 rules only, empty `/proc/net/route`, IPv4
  forwarding off, no NAT64/CLAT interfaces or routes, expected interface kinds, distinct namespace
  boundaries, no host-side veth, and an `AF_INET` external-send negative control.
* The suite includes an N6-R section that runs the actual `src/vyatta-vxlan` reconciler inside the
  VTEP namespaces. The EdgeOS configuration API, firewall dispatch, bridge helper and
  `vyatta-address` wrapper are test doubles; the kernel, `ip`, sysfs, MTU, address, recreation and
  rollback paths are real. This is explicitly partial, not hardware or EdgeOS-engine evidence.
* `.github/workflows/ci.yml` has an `ipv6-only` job on trusted events only. It depends on the
  `package` job, fetches the same-run package artifact by immutable ID/digest, runs N6-R-P against
  the exact integration `.deb`, validates the candidate-bound summary, uploads evidence on every
  outcome, and has an `always()` cleanup step. The job grants only `contents: read` and
  `actions: read`; no `pull_request_target` or publication path is used.
* `scripts/apt-update-ubuntu-only.sh` scopes CI dependency refresh to the distribution's own source
  file. The dataplane job checks for tools before acquiring them; the IPv6-only job uses the runner
  image and installs only tcpdump when capture tooling is absent.
* The existing off-device suite remains green at 598 checks (11 build + 64 helper + 122 firewall +
  93 templates + 70 mock + 16 qualification-evidence contract + 71 FRR runtime contract + 151 EVPN). The new namespace suite is separate
  and reports its own pass/fail/skip counts.

**Level C and Level D are not achieved.** Installer/management over IPv6 only is deferred to
ENG-IPV6-01/02. The CI runner and control plane remain dual-stack; GitHub Release endpoints returned
no AAAA records in the audit environment. A GitHub-hosted dual-stack runner with IPv6-only
namespaces is Level B, not Level D.

**Acceptance criteria.**

* [x] An isolated IPv6-only workload job runs on trusted push, tag, release and manual-dispatch
  events; pull requests are excluded because the job needs `CAP_NET_ADMIN`.
* [x] The isolated environment is established reproducibly and the absence of usable external IPv4
  connectivity is asserted.
* [x] Negative controls demonstrate that the assertions detect an introduced IPv4 address, route
  and policy route, and that overlay connectivity fails when the VXLAN dataplane is interrupted.
* [x] IPv6 VXLAN dataplane functionality is demonstrated (ICMPv6, NDP, TCP, UDP, routed underlay,
  encapsulation counters, MTU boundary, recreation).
* [x] The degree to which project integration code is exercised is documented (N6-R partial).
* [x] Existing dual-stack and IPv4 regression jobs remain in place.
* [x] CI dependency acquisition is scoped and does not depend on unrelated third-party repositories
  for the namespace jobs.
* [ ] A deliberately introduced IPv4-only toolchain or test-harness dependency fails the job with
  a clear error. The current negative controls validate the isolation validator and dataplane
  interruption; they do not prove that an arbitrary toolchain dependency is rejected. This
  criterion remains open.
* [x] The authoritative hosted job requires packet capture; tcpdump is installed from the
  distribution source in a separate dependency-preparation step if absent. Capture startup,
  completion, non-empty output, VXLAN/IPv6/TCP/UDP/ND observations and absence of IPv4/ARP are
  checked; a failed capture fails the job.
* [x] The authoritative hosted run passed: run 46044226321 at `7d6762f`, 113 pass / 0 fail / 2 skip, capture
  executed, reconciler executed, package/reproducibility jobs green.
* [x] The actual reconciler path is exercised for creation, IPv6 endpoint validation, address/MTU
  application, idempotent reapplication, recreation, rollback, deletion and reconciler-created
  IPv6 TCP/UDP.
* [x] Base-versus-branch package equality and published-versus-canonical package differences are
  resolved and recorded: published v0.3.0 (`c555a99a…`/`73059ba2…`) is not byte-identical to the
  canonical rebuild (`7ffe10f6…`/`6afa3f25…`) because historical mtimes were not normalized; every
  payload/control member is content-identical. See
  [`ipv6-only-qualification-evidence.md`](ipv6-only-qualification-evidence.md#51-package-integrity-reconciliation).
* [x] Candidate-package mode (N6-R-P) verifies and extracts the exact integration `.deb`, executes
  the packaged reconciler/address helper, and records candidate/package identity and exercised-file
  hashes.
* [x] `scripts/validate-ipv6-qualification-evidence.py` and 16 positive/negative fixtures validate
  candidate-bound identity, evidence hashes, required checks, permitted skips/workarounds and
  malformed or substituted evidence.
* [x] The job is ported into the trusted-release-lifecycle `ci.yml` and binds its evidence to the
  same-run package artifact, source commit, workflow identity and packaged reconciler hashes.
* [x] The evidence is wired into the release candidate manifest and publication gate (ENG-IPV6-11,
  complete: the main-branch `0.3.1` candidate is qualified as `sha256:765f7c35…`; see
  [`release-candidate-ipv6-qualification.md`](release-candidate-ipv6-qualification.md) §13).
* [x] The candidate builder supplies the validated IPv6 evidence before candidate ID/attestation;
  `validate-candidate.sh`/`check-release-gates.sh` reject missing/failed/unpermitted IPv6 checks.
  Candidate-gate fixtures are in `test/unit-release-ipv6-gate.sh`.
* [x] The hosted run itself exposed a modern-iproute2 JSON diagnostic (`info: Using default fan map
  value`) on stdout. The N6-R harness filters only that non-JSON line and records a skip; the real
  reconciler, kernel and exit statuses are unchanged. This is a test-environment compatibility shim,
  not a product fix; the supported EdgeOS behavior is unchanged. Tracked as ENG-IPV6-10.
* [ ] Level C: installer, package acquisition and management over IPv6 only. Deferred to
  ENG-IPV6-01/02.
* [ ] Level D: IPv6-only runner/control plane/source and artifact acquisition. Not achievable with
  the current GitHub-hosted infrastructure.
* [ ] Hardware qualification of the new isolation model. Not part of Level B; no production router
  was accessed.

**Evidence record:** [`ipv6-only-qualification-evidence.md`](ipv6-only-qualification-evidence.md).

---

## ENG-IPV6-04: IPv6-underlay bridged Ethernet dataplane validation

**Problem.** Bridge membership, path cost and port priority have been validated on the ER-X, but
packets over a bridged VXLAN tunnel with an IPv6 underlay were not part of the published hardware
run. The current docs state this gap.

**Technical significance.** A bridged VXLAN is a supported configuration shape. Bridge-state
reconciliation without bridged traffic evidence does not prove the dataplane, FDB learning, NDP
behavior, or MTU handling.

**Proposed validation methodology.**

1. Build a two-endpoint bridged topology with an IPv6 underlay, a bridge on each endpoint, and IPv6
   overlay addresses on the bridges.
2. Verify bidirectional ICMPv6, NDP resolution, TCP, and FDB learning.
3. Exercise bridge membership, cost and priority changes; recreate the VXLAN identity; reboot.
4. Confirm firewall attachments on the bridge port are rejected.
5. Capture counters and packet captures; record MTU behavior.

**Dependencies.** Two routers or a router plus a Linux VTEP peer; lab network; console/management
path; test plan and evidence capture.

**Acceptance criteria.**

* Bidirectional IPv6 overlay traffic passes over the bridged IPv6-underlay tunnel.
* NDP resolves and the FDB learns the peer MAC.
* Bridge membership, cost and priority survive recreation and reboot.
* Firewall attachment on the bridged VXLAN is rejected.
* The matrix row moves from partial to hardware-validated.

---

## ENG-IPV6-05: Remaining address-family hardware qualification

**Problem.** The matrix marks two combinations as implemented but not separately hardware-qualified:
IPv4 underlay with IPv6 overlay, and IPv4 underlay with dual-stack overlay. The published hardware
records also do not separately classify a full IPv4-underlay dual-stack dataplane run.

**Technical significance.** The implementation is family-independent at the VXLAN layer, but
"implemented" is not the same as "demonstrated on the supported platform." The docs must not blur
that distinction.

**Proposed validation methodology.**

1. Use the existing two-endpoint test plan and the documentation address ranges.
2. For each missing combination, verify creation, identity, MTU, bidirectional overlay traffic,
   firewall attachments in both families where applicable, recreation, rollback and save/reboot.
3. Capture `ip -j -d`, counters, `dmesg`, firewall state and packet captures.
4. Update the matrix with the exact evidence class and any limitations.

**Dependencies.** Hardware or approved lab equivalent; peer; test plan; maintenance window.

**Acceptance criteria.**

* IPv4-underlay/IPv6-overlay passes bidirectional dataplane, firewall, recreation and reboot tests.
* IPv4-underlay/dual-stack passes the same matrix.
* The matrix and README are updated with the new evidence.
* Any remaining unqualified combination is explicitly listed, not inferred from a neighboring row.

---

## ENG-IPV6-06: Consistent IPv4 and IPv6 endpoint validation

**Problem.** `vyatta-vxlan-addr` applies the multicast, loopback and unspecified checks to IPv6
only; IPv4 endpoints are checked for format and family consistency but not for those classes. The
documentation now states this asymmetry, but the validation behavior is inconsistent.

**Technical significance.** The validation boundary should be predictable across address families.
An IPv4 multicast, loopback or unspecified remote endpoint can be accepted even though the
equivalent IPv6 endpoint is rejected. This is a validation and operational-safety issue, not a
dataplane failure.

**Proposed validation methodology.**

1. Decide the policy: apply the IPv6 class rules to IPv4, or retain the asymmetry with explicit
   documentation and tests.
2. If changing behavior, implement it in `vyatta-vxlan-addr` and adjust the templates/tests.
3. Add table-driven tests for IPv4 multicast, loopback, unspecified local/remote and broadcast.
4. Re-run the helper, template, mock and namespace suites.
5. Review backward compatibility for existing accepted IPv4 configurations; this is a runtime change
   and requires separate approval.

**Dependencies.** Implementation change approval; packaging/release process; regression matrix.

**Acceptance criteria.**

* The chosen policy is documented once and tested for both families.
* Existing canonical IPv4 configurations that remain valid are not broken.
* The helper rejects or accepts the same classes consistently, with explicit messages.
* The matrix and endpoint table reflect the tested behavior.

---

## ENG-IPV6-07: External VTEP qualification over real routed networks

**Problem.** The v0.3.0 qualification deferred independent external OCI positive/negative probes.
Local VTEP results and router-originated connectivity do not prove a real routed Internet path,
external firewall behavior, PMTUD across multiple hops, or an external VTEP's configuration.

**Technical significance.** The project should not claim Internet-facing acceptance from a local
test fixture. External qualification is needed before describing the firewall and PMTUD behavior as
operationally proven over a routed path.

**Proposed validation methodology.**

1. Provision an external host on a routed network and a VTEP peer controlled by the test.
2. Run positive and negative probes for IPv4 and IPv6 overlays, underlay UDP/4789, and the native
   firewall directions.
3. Exercise PMTUD with a path MTU below 1500 and verify ICMPv6 Packet Too Big behavior.
4. Test asymmetric routing and return-path behavior.
5. Record packet captures and counters without publishing operational addresses or secrets.

**Dependencies.** External host and VTEP; routed network; test credentials kept outside the repo;
coordination with the infrastructure owner.

**Acceptance criteria.**

* The defined external probe matrix passes.
* PMTUD/PTB and firewall deny paths are demonstrated across a routed path.
* Failure modes and limitations are documented.
* No operational addresses, credentials or third-party identifiers are committed.
* The docs distinguish external evidence from local VTEP and router-originated evidence.

---

## ENG-IPV6-08: Family-selective firewall state capture

**Problem.** `src/vyatta-vxlan-firewall` `capture_state()` reads the IPv4 `iptables -S` table and
the IPv6 `ip6tables -S` table for every capture, even when only an IPv6 attachment is configured.
The supported EdgeOS platform supplies both tools, so this is not a current deployment failure. On
a kernel or userland without IPv4 firewall tooling it would be a hard dependency for an IPv6-only
attachment, and therefore for a fully IPv4-free lifecycle.

**Technical significance.** The project claims IPv6-only dataplane operation, not IPv6-only
firewall-tool availability. The distinction matters for Level C/D and for any future IPv4-less
platform. The behavior is also a performance and failure-domain consideration: an unrelated missing
IPv4 table can prevent an IPv6-only commit from capturing its pre-change state.

**Proposed validation methodology.**

1. Confirm whether the vendor engine requires both tables even for a single-family attachment.
2. Capture only the families that have configured or live attachments, while preserving the
   fail-closed semantics for an unreadable table that is actually required.
3. Add unit and mock cases for IPv6-only, IPv4-only and dual-family configurations, including a
   missing/unreadable table on the non-configured family.
4. Re-run the helper, firewall, template, mock and namespace suites.
5. Treat a behavior change as a product runtime change requiring separate approval and a release
   note.

**Dependencies.** Firewall helper ownership, vendor-engine confirmation, regression matrix.

**Acceptance criteria.**

* An IPv6-only attachment captures and restores state without requiring IPv4 firewall tooling, or
  the residual requirement is documented and justified.
* A missing table for an actually required family still fails closed.
* Dual-family behavior is unchanged.
* Tests cover the three family configurations and the failure modes.

---

## ENG-IPV6-09: Routed-underlay PMTUD and ICMPv6 Packet Too Big qualification

**Problem.** The Level B suite verifies that the VXLAN interface enforces its configured 1430-byte
MTU and that a 1383-byte payload is rejected with `-M do`. That is **local interface MTU
enforcement**, not path-MTU discovery across a routed underlay with an intermediate bottleneck. The
project documents PMTUD/PTB behavior but has no test for a path whose MTU is below 1500.

**Technical significance.** An IPv6 underlay path that cannot deliver a full-size outer packet must
generate and deliver ICMPv6 Packet Too Big so that the overlay sender can reduce its packet size.
A test that only checks the local VXLAN MTU can pass while a real routed path blackholes large
packets. The two properties must not be conflated.

**Proposed validation methodology.**

1. Extend the routed IPv6 topology with a transit bottleneck whose MTU is below the VXLAN
   underlay's nominal MTU (for example 1280 or 1400).
2. Verify the outer path drops oversized packets and returns ICMPv6 Packet Too Big with the correct
   MTU; verify the VTEP does not fragment the outer IPv6 packet.
3. Verify overlay TCP and UDP behave correctly: PMTUD-driven size reduction, no blackhole, and a
   documented failure mode when PTB is filtered.
4. Capture outer ICMPv6 PTB and inner traffic; record the exact MTU values and counters.
5. Distinguish this from the existing local `vxlan` interface MTU boundary test in the evidence
   record.

**Dependencies.** Namespace topology extension; ICMPv6-aware path; packet capture; existing level B
suite. No hardware is required for the namespace-level test; hardware PMTUD remains separate.

**Acceptance criteria.**

* A routed underlay bottleneck below 1500 bytes is demonstrated.
* ICMPv6 PTB is observed with the correct next-hop MTU, or the exact reason it is not observable is
  documented.
* Overlay TCP/UDP recovers via PMTUD or fails with an explicit, documented blackhole mode.
* The local VXLAN-MTU test remains distinct from the routed-PMTUD test in the evidence record.
* The new test is part of the authoritative CI qualification or explicitly listed as pending.

**Research result (2026-11-28).** Research and off-device experiment are complete; no product code
change is recommended. The [research record](research/vxlan-pmtud.md) and
[`test/research/vxlan-pmtud.sh`](../test/research/vxlan-pmtud.sh) cover the routed/bridged IPv6
and IPv4-underlay cases, the 1450/1400/1350/1280 egress sweep, TCP/UDP traffic, PTB suppression,
PMTU change/recovery and packet evidence. Evidence classes are **N** on the 6.8 comparison kernel,
**I/L** from the vendor 4.14.54 source, and no **H**. Findings: the routed first oversized packet
can be lost without an inner PTB; the 4.14 bridged path has no directly-bridged PTB reply; a
1280-byte IPv6 underlay cannot carry a full 1280-byte inner packet under ordinary VXLAN; IPv4
underlays may fragment at intermediate routers; TCP can recover while one-shot UDP/ICMP may not.
Physical EdgeOS 4.14/ER-X qualification remains outstanding: exact later-packet/TCP behavior,
clamp-vs-reject at 1280, one-way asymmetric paths and second-destination PMTU scoping. The research
harness is retained but is not part of mandatory CI; no workflow change is authorized.

---

## ENG-IPV6-10: Modern iproute2 JSON diagnostic tolerance

**Problem.** On the GitHub-hosted Ubuntu runner, `ip -j -d link show` emits a non-JSON diagnostic
line (`info: Using default fan map value (33)`) and, with the newer kernel exposing
`IFLA_VXLAN_FAN_MAP` to iproute2 6.1.0, a malformed `fan-map ` token inside the JSON
(`"remote6":"..."fan-map ,"local6":...`). The real `src/vyatta-vxlan` reconciler pipes that output
to `vyatta-vxlan-addr parse-live`; the parser correctly rejects it, so an otherwise valid
interface cannot be re-read. The supported EdgeOS 3.0.1 iproute2 path does not exhibit this in the
available evidence. This is a portability issue for the N6-R test environment and potentially for
a future unsupported userland.

**Technical significance.** The product's supported platform is EdgeOS 3.0.1, not Ubuntu 24.04.
The N6-R harness filters only the known diagnostic so it can exercise the real reconciler on the
hosted runner. That shim must not be mistaken for product robustness; a real deployment on a
modern iproute2 userland has not been qualified.

**Proposed validation methodology.**

1. Reproduce the diagnostic with the affected iproute2 version and record the exact versions.
2. Decide whether the product call site should tolerate a leading diagnostic before JSON parsing,
   or whether the supported-platform/version boundary should be stated explicitly.
3. If changing product behavior, add a unit test with contaminated `ip -j` output and re-run the
   helper, mock, firewall and namespace suites.
4. Remove the test-harness shim once the product boundary is resolved, or keep it as an explicitly
   named environment compatibility layer.

**Dependencies.** Product runtime change approval; supported-platform decision; iproute2 version
matrix.

**Acceptance criteria.**

* The supported EdgeOS behavior is demonstrated or explicitly stated.
* The modern-iproute2 behavior is either tolerated by the product or documented as unsupported.
* The N6-R shim is documented as a test-environment compatibility layer, not a product fix.
* The test suite distinguishes a normalized environment artifact from a real reconciler failure and
  records an explicit skip when normalization occurs.

---

## ENG-IPV6-11: Trusted release-candidate IPv6 qualification integration

**Priority: P0. This work must be complete before production release publication is enabled.**

**Status (2026-11-28): COMPLETE.** Implemented and merged (PR #10 as `fffdedd`, PR #11 as `239d59f`).
The main-branch `0.3.1` release candidate was constructed and qualified in
[run 46167297234](https://github.com/downwithbgp/edgeos-vxlan/actions/runs/46167297234) and
independently verified: candidate
`sha256:765f7c35c0fba8f013dc953550ce3cef8838eec9fbdca3432575f6f7d3bcbb4c`, build identity
`4d32840074b81ffb35f276c9bc1de823c7268068cac979a9b1091f798be5ac69`, manifest
`f5ebccdf76f5cc0d2f9d2a365e5fd3aa47842b39321b2a752762f6f59d71fe4b`; IPv6-only N6-R-P 113 pass /
0 fail / 2 permitted skips with capture and reconciler executed; attestations verified against
`refs/heads/main`. The publication-stage preflight stops at the intentional commit-A boundary (no
`v0.3.1` tag or commit-B installer pins) and publication remains disabled. See
[`release-candidate-ipv6-qualification.md`](release-candidate-ipv6-qualification.md) §13. No v0.3.1
release, tag or artifact has been published.**

The implementation is described in
[`release-candidate-ipv6-qualification.md`](release-candidate-ipv6-qualification.md). The `ci.yml`
`ipv6-only` job still qualifies a non-release CI package built in the same workflow run; the new
`release.yml` path qualifies the exact release candidate, attaches the four checks to the candidate
manifest under an immutable `build.identity`, and is enforced by `validate-candidate.sh` and
`check-release-gates.sh --candidate-dir`. Local qualification (build identity, packaged N6-R-P,
candidate finalize, validator, promotion dry-run) is recorded in that document §10, and the
hosted non-publication run on the development branch is recorded in §11. The hosted run establishes
the real workflow identity; production release-candidate qualification from `main` and publication
still require the merge and remain behind the disabled publication controls.

**Problem.** `scripts/build-release-candidate.sh` computes the candidate ID and attests
`release-candidate.json` with `qualification.checks` from `artifact-contract`, `build-metadata`,
`sbom` and `reproducibility`. `validate-candidate.sh` requires every listed check to pass but does
not require IPv6 check IDs, and `check-release-gates.sh`/`promote-release.sh` do not consume IPv6
evidence. A candidate can therefore be qualified and promoted with no isolated IPv6-only
qualification of its own artifacts.

**Technical significance.** Qualification must bind to the exact immutable artifacts that will be
published. Evidence produced against a separately rebuilt package, an earlier commit, or a
non-release CI build is not proof that a later release candidate passed. The candidate identity, the
qualified build and the published artifact must form a non-circular chain: the manifest identity is
computed after the qualification checks are attached, and the evidence references that candidate
identity without being used to derive it. A post-hoc manifest edit would invalidate the candidate
ID/attestation and is not acceptable.

**Proposed implementation.**

1. **Exact immutable candidate artifacts.** Run the N6-R-P suite against the integration `.deb`
   built by `build-release-candidate.sh` for that candidate, after build A and before candidate
   ID/attestation. Do not rebuild after qualification.
2. **Non-circular identity.** Pass the resulting `summary.json` and its SHA-256 into the candidate
   builder; append the IPv6 checks to `release/candidate-schema.json` `qualification.checks[]`
   **before** the candidate ID is computed and the manifest attested. The candidate ID must not be
   an input to the qualification run in a way that makes the evidence and the identity mutually
   dependent.
3. **Trusted workflow provenance.** Record and verify workflow run ID/attempt, workflow path, ref
   and commit, source commit and harness commit. Production candidates require `refs/heads/main`
   with the workflow commit equal to the source commit. Evidence from a non-release CI run or a
   feature branch must not be accepted for a production candidate.
4. **Mandatory check identifiers.** Require `ipv6-only-isolation`, `ipv6-only-dataplane`,
   `ipv6-only-capture` and `ipv6-only-reconciler` as named checks. A missing, failed or
   `not-performed` required check rejects the candidate.
5. **Candidate manifest integration.** Validate the evidence with
   `scripts/validate-ipv6-qualification-evidence.py` using the candidate source commit, the
   candidate package SHA-256, the trusted workflow identity and the harness commit, then attach the
   four checks with their `evidenceSha256` values to the manifest before attestation.
6. **Evidence integrity verification.** Recompute each `evidenceSha256` from the retained candidate
   evidence bytes, not from a mutable working directory and not from a self-reported field.
7. **Fail-closed release gates.** `validate-candidate.sh` requires the four check IDs and the
   recomputed hashes; `check-release-gates.sh`/`promote-release.sh` reject a candidate with a
   missing/failed/not-performed check, a mandatory-capture failure, absent reconciler execution, an
   identity mismatch, an evidence-hash mismatch or an unpermitted skip.
8. **Permitted-skip and workaround semantics.** Exactly two exceptions are permitted and must be
   declared in the manifest: the `host-global-ipv6-escape-unavailable` skip and the
   `iproute2-json-normalization` skip/workaround. Any other skip rejects the candidate. Mandatory
   capture and reconciler execution are never skippable.
9. **Positive and negative release-gate fixtures.** Extend the existing 16 evidence-binding
   fixtures with release-gate cases covering candidate ID, package digest and workflow identity
   mismatches, missing/failed/unpermitted checks, evidence tampering, a non-trusted workflow, and
   publication ordering.
10. **Non-publication hosted qualification of the combined path.** Exercise the full candidate plus
    IPv6-qualification path on a hosted run that does **not** publish, and retain the run URL,
    evidence bundle, `summary.json` hash and candidate manifest hash.

**Relationship to the accepted integration.** The recommended contract was recorded in
[`ipv6-only-qualification-ci-integration.md`](ipv6-only-qualification-ci-integration.md) §4. It is
now implemented as described above. The implementation changed `release.yml`,
`release/candidate-schema.json`, `scripts/build-release-candidate.sh`,
`scripts/validate-candidate.sh`, `scripts/check-release-gates.sh`,
`scripts/promote-release.sh`, `scripts/verify-release.sh`,
`scripts/validate-ipv6-qualification-evidence.py`, `test/ipv6-only-netns.sh` and the test suites;
it did **not** change the publication policy, the `release-publication` environment controls or
`RELEASE_PUBLICATION_ENABLED` (still unset).

**Dependencies.** Maintainer approval of the candidate-manifest and release-gate change; the
Phase III trusted release lifecycle as merged; a non-publication hosted qualification run.

**Acceptance criteria.**

* [x] The N6-R-P suite runs against the exact candidate integration `.deb` before candidate
  ID/attestation, with no rebuild between qualification and publication. (Local, §10 of the
  contract document.)
* [x] The four mandatory check IDs are present, passed and hash-verified in the candidate manifest.
* [x] The manifest identity chain is non-circular: the build identity is established before
  qualification, and the candidate ID is computed only after the checks are attached.
* [x] Workflow provenance is verified, and non-trusted or non-main evidence is rejected for a
  production candidate. (The finalize stage independently supplies expected run/attempt/path/ref/
  commit and rejects unbound evidence; fixture coverage includes unrelated run/attempt and an
  unauthorized workflow path.)
* [x] `validate-candidate.sh`, `check-release-gates.sh` and `promote-release.sh` fail closed on a
  missing/failed/not-performed check, a capture or reconciler failure, an identity or hash mismatch,
  and an unpermitted skip.
* [x] Positive and negative release-gate fixtures pass, including the candidate ID, package digest
  and workflow identity cases (`test/unit-release-ipv6-gate.sh`, 28 fixtures).
* [x] A non-publication **hosted** run exercises the combined candidate-plus-qualification path
  and its evidence is validated independently:
  [run 46096392548](https://github.com/downwithbgp/edgeos-vxlan/actions/runs/46096392548) on
  `ci/ipv6-release-qualification` (build, qualification, finalize/attest, dry-run all passed;
  publication jobs skipped; candidate/evidence/attestation verified independently). This is
  development-branch evidence, not a production publication authorization.
* [x] Release publication remains disabled: `RELEASE_PUBLICATION_ENABLED` is unset and no release or
  image was published.

---

## ENG-IPV6-12: Native/isolated FRR EVPN port and EdgeOS coexistence

**Problem.** The IPv6 EVPN reference fabric works with FRR 10.7.1 on x86_64, and the target FDB
netlink contract is source-compatible with 4.14.54-UBNT. Phase IV resolved the former MIPS build
blocker: FRR 10.7.1 builds with vtysh after cross-building readline/ncurses and a host Python 3.8,
produces o32/MIPS32r2/FPXX ELF objects that load through the EdgeOS 3.0.1 loader/libc, and MIPS bgpd
exchanges IPv6 BGP and EVPN type 2/3 routes with native FRR and GoBGP under qemu in isolated
namespaces. The remaining work is not compilation: it is target-kernel/hardware qualification,
VNI/FDB programming, resource measurement on the ER-X and the ownership boundary with EdgeOS
`nsm`/`ribd`/Quagga.

**Technical significance.** Native or isolated FRR is the smallest protocol surface: it uses FRR's
existing EVPN/Zebra dataplane path and needs no custom agent. The external-interface research does not
find a viable option C that relies only on the investigated FRR 10.7.1 interfaces (FPM,
`dplane_fpm_nl`, ZAPI) without a custom agent: FPM exports L2 FDB state but accepts only route
notifications inbound, and ZAPI is an internal protocol requiring a custom client. This is scoped to
those interfaces and versions, not a claim that every possible external architecture is impossible.
Option D (custom agent) would own local MAC learning, FDB synchronization, withdrawal/replay, reconnect
and partial `master self` failure recovery; it is not a small integration. The remaining uncertainty is
the embedded build/resource envelope and the ownership boundary with the EdgeOS Quagga-family stack.
Phase IV resolved the build and protocol questions; the roadmap now recommends dedicated-namespace
qualification as the next step.

**Phase IV result and remaining validation.**

1. Completed: `--disable-vtysh` reproduced and bypassed with a supported vtysh build;
   readline/ncurses and a host Python 3.8 were cross-built/built without an FRR source patch.
2. Completed: stripped `bgpd`/`zebra`/`vtysh` and `NEEDED`/GLIBC-symbol reports; highest required
   symbol is `GLIBC_2.19` against target glibc 2.24.
3. Completed: ELF loading, daemon startup, ZAPI/VTY sockets, IPv6 BGP and EVPN type 2/3
   reception/withdrawal under qemu with the EdgeOS userspace loader/libc. This is not target-kernel
   evidence.
4. Pending: authorized hardware RSS/PSS, flash footprint, startup time and coexistence with EdgeOS
   `nsm`/`ribd`/Quagga; do not extrapolate qemu or x86_64 measurements.
5. Pending: a single-writer VXLAN/bridge/FDB ownership boundary, VNI import and a reconciliation
   policy for restart, interface delete/recreate and partial programming.

**Known Phase IV limitations.**

* `mgmtd` is built unconditionally in FRR 10.7.1; `--disable-mgmtd` only changes an unused automake conditional/define; the test client is gated by `HAVE_MGMTD_TESTC`.
  The coherent mgmtd+zebra stack is blocked by a demonstrated unaligned 32-bit store in
  `lib/mgmt_msg.c:330` (`sw s6,4(v0)`), which raises SIGBUS on strict-alignment MIPS; native x86 is
  healthy. The research-only `memcpy` correction is not adopted or runtime-qualified. mgmtd alone is
  stable; the accepted operational baseline remains no-mgmtd. See
  [`frr-mips-mgmtd-followup.md`](research/frr-mips-mgmtd-followup.md). Superseded by the Phase VI
  result below: the correction is retained as an upstream-format patch and the coherent MGMTd build
  is physically qualified.
* qemu-user cannot create a `NETLINK_GENERIC` socket (errno 120) and selected `NETLINK_ROUTE`
  messages return `EOPNOTSUPP`; AF_BRIDGE/FDB and VXLAN forwarding are unqualified. Generic-netlink
  failure is not evidence that FDB programming is blocked.
* MIPS bgpd's `update-source` requirement is ordinary FRR peer-interface association for a directly
  connected IPv6 link-local next hop, not a MIPS portability defect; `no bgp ebgp-requires-policy` is
  a laboratory-only simplification.
* The mgmtd-enabled minimal stripped deployment is 20,181,074 bytes (5,924,302 compressed), an
  894,966-byte delta over the accepted 19,286,108-byte minimal deployment. The 5,988/6,384/5,924 KiB
  values are guest `show memory` mallinfo values, not complete process memory; qemu RSS is
  emulator-inclusive and is not ER-X RSS.
* The cross kernel headers are 4.9.25; the target is 4.14.54-UBNT. Host Python 3.8 is a build-only
  requirement. The exact target glibc patch level (`2.24-11+deb9u4`) differs from the sysroot
  (`2.24-10`); symbol-version compatibility is verified, patch-level behavior is not.
* No MIPS-controlled VXLAN forwarding, ER-X RSS/flash measurement, production package or EdgeOS
  coexistence result exists at the Phase IV boundary; the physical Phase V result below supersedes
  this for the research configuration. The Phase V H0-H7 gates are in
  [`frr-mips-mgmtd-followup.md`](research/frr-mips-mgmtd-followup.md).

**Phase V physical result (2026-11-29).** Phase V was executed on
`research/physical-erx-evpn`; see [`evpn-physical-erx.md`](research/evpn-physical-erx.md). On the
physical ER-X, native MIPS FRR 10.7.1 established IPv6 BGP EVPN with a separate FRR 10.7.1
reference VTEP on a separate host (same implementation), each side originated and received type 3,
type 2 MAC-only and type 2 MAC/IP routes (the record has a separate per-side origination/reception
table),
programmed the vendor 4.14 VXLAN/bridge FDB (remote MAC, all-zero flood, master/self), and
forwarded tenant IPv6 ND/ICMP/TCP/UDP/multicast/broadcast over VNI 5001 with 0% loss on the
tested flows. This is H evidence, Level A with IPv4 management (SSH), in one isolated namespace
with one physical ER-X, one L2VNI and one reference VTEP (both FRR 10.7.1; not a
cross-implementation result); it is not a
product/reconciler/package qualification. The accepted `--disable-mgmtd` build exhibits a
persistent northbound notification loop on the target (~13% CPU, ~38 KB/s log, 25.5 MB in ~11 min)
and is explicitly unsuitable for unbounded operation; the mgmtd+zebra stack remains blocked by
the unaligned `mgmt_msg_hdr` SIGBUS, an explicit engineering blocker. The RSS/PSS cover the
no-MGMTd build only and are not a complete MGMTd-enabled resource qualification; the 192 MB
per-daemon cap is containment, not an aggregate budget for the 256 MB device. The primary next
step is the `memcpy`/local-header correction plus a
runtime-qualified mgmtd build, then a second reference VTEP/mobility/route-churn run and a target
capture mechanism. Target-specific limitations recorded in the Phase V record:
`RTNLGRP_TUNNEL`/`RTNLGRP_BRVLAN` EINVAL; no ethtool `NETLINK_GENERIC`; all-device AF_BRIDGE dump
EINVAL; `ip -f bridge neigh del` MAC syntax; no tcpdump/strace/tc/ethtool; AF_PACKET on the
production LAN VLAN macvlan captures 0; one non-fatal `RTM_DELNEIGH` ENOENT during re-add; 15 TX
drops on `vxe5` (aggregate counter; relationship to tested flows unknown). VXLAN/bridge
interfaces were manual scaffolding; the MAC/IP NLRI used an identified
diagnostic SVI/static-neighbor input, not a manual remote FDB.

**Phase VI stabilization result (2026-11-29).** Phase VI was executed on
`research/frr-mips-stabilization`; see
[`frr-mips-stabilization.md`](research/frr-mips-stabilization.md). The send-side
`mgmt_msg_hdr` store was reproduced as a minimal real-`libfrr` SIGBUS
(`sw s6,4(v0)` at stream offset 9), corrected with an aligned local header and
`memcpy()` (MIPS `swl`/`swr`), and covered by an upstream-format regression
test that fails on strict-alignment MIPS and under UBSan and passes with the
patch. A coherent `--enable-mgmtd` MIPS build from the pinned 10.7.1 source
plus both patches was qualified off-device for mgmtd/zebra/bgpd/vtysh,
configuration transactions, ZAPI, IPv6 BGP EVPN with GoBGP, and restart, then
deployed privately to the ER-X. On the physical target the MGMTd stack
registers zebra as backend client 1, the no-MGMTd `NB_OP_CHANGE`/`BE-client`
loop is absent, an IPv6 BGP EVPN session with a separate Linux VTEP is
established, zebra programs the vendor FDB, and tenant IPv6 forwarding works.
Five- and thirty-minute stability milestones passed with 0 SIGBUS/loop
events, ~24,314 KiB (~23.7 MiB) aggregate PSS, and a large `MemAvailable`
margin; the two-hour milestone and the multipoint/mobility/route-scaling
extension are recorded in the Phase VI record. Endpoint relocation and remote
FDB replacement are claimed, but MAC Mobility extended-community sequence
processing was not observed and is not claimed. Route-scaling wall times
include controller/CLI overhead and are not intrinsic ER-X capacity; the
global-RIB, imported-VNI and per-device FDB counts are different aggregate
objects. Remaining limitations are the target capture mechanism (inner Ethernet
on `vxe6` versus outer packets on the underlay), the aggregate-only resource
guard (the 4.14 kernel exposes no cgroup memory controller), the Phase V/VI
firewall-count reconciliation, and the research-only packaging/coexistence
boundary.

**Phase IX-A architecture (2026-11-30).** The modular product architecture is recorded in
[`architecture/ADR-native-evpn-integration.md`](architecture/ADR-native-evpn-integration.md), with
the proposed configuration grammar in
[`architecture/evpn-configuration-model.md`](architecture/evpn-configuration-model.md) and the
lifecycle/security model in [`architecture/evpn-lifecycle.md`](architecture/evpn-lifecycle.md).
The decision keeps one repository, preserves the static VXLAN and kernel-module boundaries,
including the existing exact dependency pins and `install.sh` static semantics, adds an
optional `edgeos-evpn` package and a private `edgeos-frr-runtime`, and runs FRR in a dedicated
network namespace so it cannot modify default-namespace routing/FDB state. The runtime-consumer
contract is a static manifest and exact version pin, not a plugin framework; the versioned runtime
directory is a layout property, not simultaneous multi-version support. It selects traditional
one-device-per-VNI L2 EVPN type 2/3 on an IPv6 underlay and explicitly does not claim L3VNI/IRB,
type 5, multihoming, SVD, hardware offload or IPv4 EVPN. Complete MAC Mobility sequence processing
and competing-advertisement resolution are unqualified, with native FRR behavior preserved. No
product code, package, installer, CI/release change or hardware claim is made by Phase IX-A.
Remaining gates include the EdgeOS-bridge veth-port preservation assumption, the dedicated-FRR-user
model, namespace firewall/HNAT boundaries, reproducibility/licensing of the runtime, and the IX-D
physical qualification. The implementation milestones are IX-B (reproducible runtime package),
IX-C (native configuration/reconciliation), IX-D (physical lifecycle qualification) and IX-E
(experimental release preparation).

**Phase IX-C implementation (2026-11-30).** The optional `edgeos-evpn` application is implemented
in `packages/edgeos-evpn` and off-device qualified in the scope recorded in
[`architecture/evpn-implementation.md`](architecture/evpn-implementation.md). The package adds the
native `protocols evpn` tree, generation-bound namespace reconciliation with authorization/watchdog
recovery, a coherent-MGMTd FRR 10.7.1 supervisor consuming the exact IX-B runtime contract, a
resource guard and read-only operational commands. The off-device suite is 574 checks (447 static +
127 EVPN); two clean package builds are byte-identical; two-site and three-site/external-RR native
reference integration demonstrates EVPN type 2/3 and tenant IPv6 forwarding. The bridge-preservation
assumption remains a blocking activation gate; packaged-MIPS dataplane, target dpkg/systemd,
four-package transaction, boot/upgrade and physical resource thresholds remain IX-D gates. No
physical router was accessed and no release was produced.

**Phase IX-B implementation (2026-11-30).** The `edgeos-frr-runtime` package implementation is recorded in
[`architecture/frr-runtime-implementation.md`](architecture/frr-runtime-implementation.md),
with the consumer contract in
[`architecture/frr-runtime-consumer-contract.md`](architecture/frr-runtime-consumer-contract.md)
and the emulated target userspace record in
[`architecture/frr-runtime-target-capabilities.md`](architecture/frr-runtime-target-capabilities.md).
An actual `mipsel` Debian package (5,051,256 bytes, SHA-256
`a88bc351…`) was built from pinned inputs, installed with the target
dpkg 1.18.25 in a retained-rootfs fixture, and exercised through the
package-installed mgmtd/zebra/bgpd/vtysh under qemu.  The target
lifecycle suite passed 55/55 checks, the MGMTd alignment regression
passed against the packaged `libfrr`, and two independent clean builds
are recorded.  The runtime includes the two retained alignment patches
and starts nothing on install.  Remaining limitations are explicit:
the qemu-user netlink overrun stops zebra after mgmtd registration; the
no-mgmtd workaround is not a supported mode; EVPN type 2 MAC-only was
not re-originated by the GoBGP CLI; physical installation, boot,
vendor-kernel FDB/forwarding, dedicated-user capabilities and the
four-package transaction remain IX-D gates.  No artifact was published,
tagged or merged.

**Dependencies.** A target-compatible MIPS toolchain/sysroot (the Debian 9.13 crossenv is close),
readline/ncurses for `mipsel`, FRR 10.7.1 source, the target 4.14.54-UBNT kernel, and an authorized
hardware session for the final measurements.

**Acceptance criteria.** A reproducible stripped FRR `bgpd`/`zebra` binary for `mipsel`, a documented
dependency and GLIBC-symbol report, a qemu startup check that is clearly distinguished from target
kernel behavior, and—only after hardware authorization—measured RSS/flash plus an explicit EdgeOS
FDB/route ownership design.

**References.** [`docs/research/evpn-reference-fabric.md`](research/evpn-reference-fabric.md),
[`docs/research/frr-mips-feasibility.md`](research/frr-mips-feasibility.md),
[`docs/research/evidence/evpn-mips/`](research/evidence/evpn-mips/),
[`docs/research/evpn-kernel-capabilities.md`](research/evpn-kernel-capabilities.md).

---

## ENG-PERF-01: MT7621 forwarding-performance baseline and acceleration boundaries

**Status (2026-11-29/30).** Phase VII (A and B) was executed on
`research/mt7621-forwarding-performance`; see
[`mt7621-forwarding-performance.md`](research/mt7621-forwarding-performance.md),
[`mt7621-forwarding-performance-b.md`](research/mt7621-forwarding-performance-b.md),
and the
[`test/research/mt7621-performance/`](../test/research/mt7621-performance/) helpers/evidence.

**Results.** The production HNAT is live and offloads eligible IPv4/IPv6 TCP/UDP flows in
hardware, bypassing the research namespace and hairpinning same-port flows. Its measured
path is 411–503 Mbps TCP and up to ~355 Mbps at 1400 B UDP (0–11% loss) at 4–14% ER-X CPU,
but 44–80% loss for 64–512 B UDP at the actual offered rates. The HNAT transit matrix shows
no `itf0`/`eth1`/`switch0.65` drop deltas; the earlier ~224k `itf0` rise was an ER-X
userspace-endpoint diagnostic before the matrix, not the matrix itself. The ICMP software
path is lossless at 1.4–7.1 kpps at 10–51% CPU (the host generator limits). Static VXLAN is
183 Mbps TCP over an IPv6 underlay and 214 Mbps over an IPv4 underlay (direct endpoint
baselines 558/510.6 Mbps; the original 372 Mbps "IPv4" baseline was an IPv6 run and is
withdrawn), with large UDP at 50 Mbps and 0% loss and 64 B endpoint-limited; the
encap/decap + bridge/veth path is CPU-only and has no hardware VXLAN offload.
Phase VII-B B4 measured EVPN E01–E05, the matched static control, multipoint
HER/withdrawal, latency under load and the 10/100/1,000-route persistent API
generation: TCP 233–248 Mbps single-flow and 294 Mbps four-flow, 1,000 routes
in 702 ms API submission with 1,000 synthetic FDB entries, and real-tenant
pings 0% at the 1,000-route snapshot; the exact Phase VI runtime/functional
evidence and the static-VXLAN dataplane carry them.
P03 software bridge failed to forward and is a limitation. No production config, route,
firewall, Route64, offload, affinity or kernel module was changed; the config hash, BGP
state, normalized firewall hashes, Route64 and memory were verified after cleanup.

**Phase VII-B corrections (2026-11-30).** The Phase VII-A baseline-family and `itf0`
attribution errors are corrected in the record §1.1/§12 and
[`evidence/corrections/`](../test/research/mt7621-performance/evidence/corrections/). The
corrected direct IPv4 endpoint baseline is 510.6 Mbps TCP; the `vxlan-static.sh` baseline
family bug is fixed. The B0 fresh baseline matched H0. B0–B5 are complete; the B4
EVPN/static/HER/latency/API results and the B5 profiling/ranking/HNAT
procedure/cleanup are in the B-phase record. A final-review record consolidates Phase VII
and corrects the B4/B5 final-summary readings; see
[`mt7621-forwarding-performance-final-review.md`](research/mt7621-forwarding-performance-final-review.md).

**Dependencies.** A maintenance window and explicit authorization for the global
HNAT-disabled comparison; a second host/port for a two-port switch comparison; target
function-level profiling tooling (cross-built `perf`/oprofile/gdb/strace or kernel
ftrace/kprobes plus debug symbols); a paced generator or second host for the UDP and
small-packet ceiling.

**Acceptance criteria.** The Phase VII-B record (B0–B5) is reproducible from the committed
helpers and evidence; the HNAT/software boundary is established with
counters/captures/negative controls; the VXLAN and EVPN comparisons state their
endpoint/topology limits; the cleanup leaves production unchanged. The global HNAT
procedure is a separate authorization deliverable; the Phase VIII implementation ranking
is in the B5 record §7.2 and the B5 evidence.
