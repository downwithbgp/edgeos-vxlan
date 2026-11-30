# Documentation map

This is the entry point for the repository's documentation. The current guides describe the
implementation and its supported deployment models. Historical release records and point-in-time
audit records are kept separate so that an old candidate result is not mistaken for current
guidance.

The primary deployment model uses IPv6; IPv4 remains supported for interoperability and existing
deployments. The documentation starts with IPv6 because that is the primary model for new
deployments, not because IPv4 is unsupported.

## Current guides

| Document | Purpose |
|---|---|
| [`../README.md`](../README.md) | Install, package summary, primary configuration, limitations |
| [`architecture.md`](architecture.md) | Layer model, VTEP endpoint rules, MTU terminology, scope, standards and applicability |
| [`deployment.md`](deployment.md) | Six deployment scenarios with both endpoints, IPv6 operations, IPv6-only assessment, troubleshooting |
| [`edgeos-evpn.md`](edgeos-evpn.md) | Phase IX-C optional native EVPN application: package, schema examples, operational commands, lifecycle, bridge-preservation gate, security and qualification limits |
| [`native-firewall.md`](native-firewall.md) | Firewall attachments, underlay peer filtering, lifecycle, bridged and routed semantics, verification |
| [`interface-lifecycle.md`](interface-lifecycle.md) | Reconciliation, rollback, deterministic MACs, EdgeOS integration, boot, removal, diagnostics |
| [`kernel-provenance.md`](kernel-provenance.md) | Kernel module provenance, CVE-2022-50405 backport, compatibility evidence, package build |
| [`address-family-support-matrix.md`](address-family-support-matrix.md) | Implementation, inferred, automated, simulated, namespace and hardware evidence by combination |
| [`engineering-backlog.md`](engineering-backlog.md) | Repository-local engineering proposals and acceptance criteria; no remote issues created |
| [`trusted-release-lifecycle.md`](trusted-release-lifecycle.md) | Phase III trusted release lifecycle: architecture, candidate identity, provenance/SBOM, publication authorization and verification |
| [`repository-governance.md`](repository-governance.md) | Enforced branch/tag rulesets, required PR checks, publication environment, immutable releases, Actions restrictions and recovery |
| [`release-activation-runbook.md`](release-activation-runbook.md) | Activation procedure: unverifiable settings, enablement variables, sequence, emergency disable, recovery and first-release acceptance criteria |
| [`ipv6-only-qualification.md`](ipv6-only-qualification.md) | Level A–D qualification model, Level B isolation contract, threat model and CI integration |
| [`ipv4-dependency-inventory.md`](ipv4-dependency-inventory.md) | Repository-wide IPv4 dependency audit and external service limitations |
| [`ipv6-only-qualification-evidence.md`](ipv6-only-qualification-evidence.md) | Validation record for the Level B suite, package-integrity reconciliation and the current CI status |
| [`ipv6-only-qualification-ci-integration.md`](ipv6-only-qualification-ci-integration.md) | How the IPv6-only job integrates with the trusted release lifecycle (PR #8/PR #9) |
| [`release-candidate-ipv6-qualification.md`](release-candidate-ipv6-qualification.md) | Release-candidate IPv6 qualification: build identity, evidence binding, gates, governance recommendations, local qualification record |

## Current architecture decisions

| Document | Purpose |
|---|---|
| [`architecture/ADR-native-evpn-integration.md`](architecture/ADR-native-evpn-integration.md) | Phase IX-A decision: four-package modular EVPN product, dedicated network namespace, private FRR runtime, file/resource ownership, compatibility and IX-B..IX-E implementation gates. |
| [`architecture/evpn-configuration-model.md`](architecture/evpn-configuration-model.md) | Proposed `protocols evpn` grammar, validation, generated FRR mapping, op-mode commands and complete static/two-site/three-site/route-reflector examples. |
| [`architecture/evpn-lifecycle.md`](architecture/evpn-lifecycle.md) | Desired-state state machine, generation-bound mutation authorization, failure recovery, resource/security model and lifecycle test gates. |
| [`architecture/evpn-implementation.md`](architecture/evpn-implementation.md) | Phase IX-C implementation and off-device qualification record: package identity, validation, reconciliation, authorization/watchdog, FRR lifecycle, deviations, evidence matrix, resource accounting and IX-D gates. |
| [`architecture/frr-runtime-implementation.md`](architecture/frr-runtime-implementation.md) | Phase IX-B implementation record: private FRR 10.7.1 package, pinned inputs, reproducibility, lifecycle guard, ELF/ABI evidence, corresponding source and remaining gates. |
| [`architecture/frr-runtime-consumer-contract.md`](architecture/frr-runtime-consumer-contract.md) | Phase IX-B runtime-consumer contract for `edgeos-evpn` and future routing applications. |
| [`architecture/frr-runtime-target-capabilities.md`](architecture/frr-runtime-target-capabilities.md) | Emulated EdgeOS 3.0.1 userspace capability record: dpkg, systemd, shells, locking, capabilities and open IX-C/IX-D gates. |
| [`architecture/frr-runtime-security-inventory.md`](architecture/frr-runtime-security-inventory.md) | Phase IX-B component-level dependency and privilege security inventory: NVD/Debian triage, unresolved applicability, target-baseline risk and build-provenance limitations. |

These are architecture decisions, not product support claims. The current supported product remains
the static VXLAN integration described by the guides above. The optional `edgeos-evpn` application
is implemented in Phase IX-C and off-device qualified only; it is not physically qualified, not
release-ready and its tenant activation remains gated by the hardware bridge-preservation record.
See [`architecture/evpn-implementation.md`](architecture/evpn-implementation.md) and
[`research/evidence/evpn-product/`](research/evidence/evpn-product/).

## Research records

| Document | Scope |
|---|---|
| [`research/vxlan-pmtud.md`](research/vxlan-pmtud.md) | ENG-IPV6-09 routed-underlay PMTUD, fragmentation and ICMPv6 Packet Too Big research; off-device evidence, conclusions and outstanding physical qualification |
| [`research/evpn-kernel-capabilities.md`](research/evpn-kernel-capabilities.md) | EVPN Phase I target-kernel capabilities and multipoint VXLAN feasibility. |
| [`research/frr-mips-feasibility.md`](research/frr-mips-feasibility.md) | FRR 10.7.1 MIPS build, ABI closure and IPv6 BGP/EVPN protocol operation. |
| [`research/frr-mips-mgmtd-followup.md`](research/frr-mips-mgmtd-followup.md) | MGMTd build clarification and the pre-stabilization runtime findings. |
| [`research/frr-mips-stabilization.md`](research/frr-mips-stabilization.md) | MGMTd alignment correction, physical IPv6 EVPN, multipoint operation and route scaling. |
| [`research/evpn-physical-erx.md`](research/evpn-physical-erx.md) | Physical ER-X IPv6 EVPN, vendor-kernel FDB programming and tenant forwarding. |
| [`research/evidence/evpn-product/`](research/evidence/evpn-product/) | Phase IX-C off-device qualification summary, final package/reproducibility identity, two-site and three-site/external-RR integration, failure injection, coexistence and resource accounting. |
| [`research/mt7621-software-forwarding-optimization.md`](research/mt7621-software-forwarding-optimization.md) | Phase VIII-B forwarding measurement, mutation-authorization correction and retain-baseline decision. |
| [`research/mt7621-forwarding-performance-final-review.md`](research/mt7621-forwarding-performance-final-review.md) | Phase VII final review: EVPN forwarding comparison, limitations and ranked optimization proposals. |

## Current release records

| Document | Scope |
|---|---|
| [`v0.3.0-release-notes.md`](v0.3.0-release-notes.md) | v0.3.0 release notes and artifacts |
| [`v0.3.0-support-boundary.md`](v0.3.0-support-boundary.md) | Supported firewall configuration workflows and security contract |
| [`v0.3.0-edgeos-scripted-commit-limitation.md`](v0.3.0-edgeos-scripted-commit-limitation.md) | EdgeOS 3.0.1 scripted-commit firewall limitation |
| [`v0.3.0-architecture.md`](v0.3.0-architecture.md) | Native firewall integration architecture decision |
| [`v0.3.0-hardware-qualification-report.md`](v0.3.0-hardware-qualification-report.md) | RC5 hardware qualification report |
| [`v0.3.0-vxlan41913-migration-record.md`](v0.3.0-vxlan41913-migration-record.md) | Operational `vxlan41913` migration record |
| [`release-engineering-hardening.md`](release-engineering-hardening.md) | Post-v0.3.0 release engineering hardening record |

These are dated records. Where a record says a procedure was not executed, that statement remains
true for that record; use the current guides for current status.

## Point-in-time audit records

| Document | Scope |
|---|---|
| [`audit/2026-11-documentation-audit.md`](audit/2026-11-documentation-audit.md) | Documentation audit and final maintainer-review record. It records what was reviewed and changed at a point in time; it is not current operational guidance. |

## Historical records

These are preserved as the evidence trail for the v0.2.1 → v0.2.2 IPv6-underlay work and the
earlier release candidates. They are not the current entry point and are not rewritten when a later
qualification changes the status.

| Group | Documents |
|---|---|
| Issue #3 investigation and planning | [`issue-3-ipv6-assessment.md`](issue-3-ipv6-assessment.md), [`issue-3-implementation-plan.md`](issue-3-implementation-plan.md), [`issue-3-change-inventory.md`](issue-3-change-inventory.md), [`issue-3-risks-and-open-questions.md`](issue-3-risks-and-open-questions.md), [`issue-3-test-plan.md`](issue-3-test-plan.md), [`issue-3-pr-draft.md`](issue-3-pr-draft.md) |
| Issue #3 evidence and acceptance | [`issue-3-hardware-evidence.md`](issue-3-hardware-evidence.md), [`issue-3-acceptance-criteria.md`](issue-3-acceptance-criteria.md), [`issue-3-hardware-validation-runbook.md`](issue-3-hardware-validation-runbook.md), [`issue-3-partial-commit-analysis.md`](issue-3-partial-commit-analysis.md) |
| Issue #3 release records | [`issue-3-release-candidate.md`](issue-3-release-candidate.md), [`issue-3-release-candidate-rc2.md`](issue-3-release-candidate-rc2.md), [`issue-3-deployment-runbook.md`](issue-3-deployment-runbook.md), [`issue-3-stable-release-readiness.md`](issue-3-stable-release-readiness.md), [`issue-3-v0.2.2-release-gate.md`](issue-3-v0.2.2-release-gate.md), [`release-notes-v0.2.2.md`](release-notes-v0.2.2.md) |
| v0.3.0 candidate and evidence records | [`v0.3.0-platform-investigation.md`](v0.3.0-platform-investigation.md), [`v0.3.0-implementation-plan.md`](v0.3.0-implementation-plan.md), [`v0.3.0-off-device-evidence.md`](v0.3.0-off-device-evidence.md), [`v0.3.0-rc1-artifacts.md`](v0.3.0-rc1-artifacts.md), [`v0.3.0-rc2-artifacts.md`](v0.3.0-rc2-artifacts.md), [`v0.3.0-rc3-artifacts.md`](v0.3.0-rc3-artifacts.md), [`v0.3.0-rc3-evidence.md`](v0.3.0-rc3-evidence.md), [`v0.3.0-rc4-artifacts.md`](v0.3.0-rc4-artifacts.md), [`v0.3.0-rc5-artifacts.md`](v0.3.0-rc5-artifacts.md), [`v0.3.0-first-hardware-session.md`](v0.3.0-first-hardware-session.md), [`v0.3.0-first-hardware-session-record.md`](v0.3.0-first-hardware-session-record.md), [`v0.3.0-hardware-acceptance.md`](v0.3.0-hardware-acceptance.md), [`v0.3.0-maintainer-review.md`](v0.3.0-maintainer-review.md), [`v0.3.0-release-readiness.md`](v0.3.0-release-readiness.md), [`v0.3.0-security-invariants-review.md`](v0.3.0-security-invariants-review.md) |

## Evidence classes

The repository uses these labels consistently:

* **Implementation** — code, templates, or configuration grammar supports the behaviour.
* **Automated off-device** — the `test/` suites; no router required.
* **Simulated EdgeOS** — the vendor configuration engine under qemu, or the emulated-engine records.
* **Linux network namespace** — general-Linux dataplane semantics; not EdgeOS validation.
* **N6** — the isolated IPv6-only Linux namespace topology; no usable external IPv4 connectivity
  in the workload. **N6-R** is the same topology with the actual source reconciler and test doubles
  for the EdgeOS configuration API and firewall dispatch. **N6-R-P** executes the hash-checked
  packaged reconciler/address helper from a candidate `.deb`. None is hardware or MIPS-kernel
  evidence.
* **Physical hardware** — demonstrated on the supported ER-X; the record is cited.
* **Inferred** — expected from Linux VXLAN behaviour or the implementation, but not directly
  demonstrated on the supported platform. It is not a hardware result.
* **Not exercised** — no evidence at that class. Do not infer a pass from another class.

The authoritative combination-by-combination view is
[`address-family-support-matrix.md`](address-family-support-matrix.md).

## Maintenance rules

1. Keep current guides, release records, audit records and historical records separate.
2. Put the primary deployment example first; keep IPv4 examples complete but not as the default
   mental model.
3. Keep one canonical source per claim: deployment for configuration examples and operations,
   `architecture.md` for the static layer model and MTU, `architecture/` for EVPN product decisions,
   native-firewall for firewall semantics, interface-lifecycle for reconciliation,
   kernel-provenance for module/build evidence, and the support matrix for validation status.
4. Use `2001:db8::/32` for IPv6 examples and RFC 5737 prefixes for IPv4 examples.
5. Do not claim a combination, IPv6-only environment, or external probe result without citing the
   evidence class. State the Level A–D boundary when discussing "IPv6-only"; a dual-stack runner
   with IPv6-only namespaces is Level B, not Level D.
