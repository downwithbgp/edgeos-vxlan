# AGENTS.md — repository engineering rules

This file is the standing instruction set for human and autonomous contributors. It is deliberately
short. The authoritative details are in `docs/`; follow the linked document when a rule needs
context.

## 1. Product scope

`edgeos-vxlan` is a fixed-remote Linux VXLAN integration for EdgeOS 3.0.1 on the ER-X
(`ER-e50`, Linux `4.14.54-UBNT`). It is not an EVPN/control-plane implementation, a dynamic tunnel
manager, or a general-purpose router configuration framework. Do not expand the product scope as a
side effect of a test or documentation change.

The supported platform, package payload and public CLI are narrow by design. Changes to installer
behavior, package payload, kernel modules, templates, runtime semantics or public CLI require
explicit maintainer approval; they are not part of a CI/test-infrastructure task.

## 2. IPv6-first, IPv4 interoperable

* **IPv6 is the default** for new architecture, examples and test topology.
* **IPv4 remains supported** for interoperability and existing deployments. Preserve IPv4 and
  dual-stack regression coverage; do not replace it with IPv6-only tests.
* **Do not make IPv4 connectivity an implicit prerequisite** for a new IPv6 feature. If a path
  needs IPv4, state why and record the limitation.
* Use documentation addressing: `2001:db8::/32` for IPv6, RFC 5737 prefixes for IPv4. Use `/64` for
  ordinary segments; use `/127` only with a stated reason.
* Distinguish the underlay, VTEP endpoint, encapsulation, overlay Ethernet, overlay Layer 3 and
  management layers. An IPv6 underlay does not imply an IPv6 overlay.

## 3. Qualification levels and evidence

Do not write "IPv6-only" without stating the level:

| Level | Meaning |
|---|---|
| **A** | IPv6 dataplane over dual-stack infrastructure |
| **B** | Isolated IPv6-only workload environment |
| **C** | IPv6-only installation, management and lifecycle |
| **D** | IPv6-only runner, CI control plane, source/dependency/artifact acquisition |

A dual-stack GitHub-hosted runner that creates IPv6-only namespaces is **Level B, not Level D**.
The current status is in `docs/ipv6-only-qualification.md` and the support matrix.

Evidence classes are not interchangeable:

* **I** implementation, **A** automated off-device, **S** simulated EdgeOS, **N** general Linux
  namespace, **N6** isolated IPv6-only namespace, **N6-R** isolated namespace with the actual
  reconciler and test doubles, **H** physical hardware, **L** inferred, **—** not exercised.
* A namespace result is not hardware qualification. A generic Linux bridge result is not EdgeOS
  bridged-dataplane qualification. A mock is not the vendor configuration engine.
* Do not claim absence of an IPv4 dependency because one ping or capture passed. Use the explicit
  assertions and negative controls, and state what was not inspected.

Technical claims must cite reproducible evidence: a command, a test name, a CI job, a commit, a
recorded artifact or a cited document. If a claim cannot be established without hardware or an
external service, record the limitation and defer it; do not weaken the requirement or fabricate a
result.

## 4. Build, test and validation

Run the relevant checks before committing:

```bash
bash test/run.sh
shellcheck install.sh scripts/*.sh build/frr-runtime/*.sh test/*.sh test/lib/*.sh \
  debian/*.preinst debian/*.postinst debian/*.prerm debian/*.postrm \
  src/vyatta-vxlan src/vyatta-vxlan-bridge src/vyatta-vxlan-firewall \
  packages/edgeos-evpn/src/evpn-common.sh packages/edgeos-evpn/src/evpn-config.sh \
  packages/edgeos-evpn/src/evpn-reconcile packages/edgeos-evpn/src/evpn-watchdog \
  packages/edgeos-evpn/src/evpn-instance-run packages/edgeos-evpn/src/evpn-guard \
  packages/edgeos-evpn/src/evpn-service-precheck packages/edgeos-evpn/src/evpn-show \
  packages/edgeos-evpn/src/evpn-vtysh packages/edgeos-evpn/test/*.sh
perl -c src/vyatta-vxlan-addr
git diff --check
```

The off-device baseline is **725 checks** (11 build + 64 helper + 122 firewall + 93 templates +
70 mock + 16 qualification-evidence contract + 71 FRR runtime contract + 278 EVPN).  With the
retained vendor rootfs (`EVPN_VENDOR_ROOTFS`), the EVPN native-template suite additionally runs
the actual vendor parser and operational wrapper, adding 31 checks (EVPN 309, total 756). Keep it green. If you add or remove checks, update the count in the current docs, not in
historical release records.

Privileged namespace suites:

```bash
sudo REQUIRE_NETNS_TEST=1 bash test/integration-netns.sh
sudo REQUIRE_NETNS_TEST=1 REQUIRE_CAPTURE=1 REQUIRE_RECONCILER=1 \
  EVIDENCE_DIR=/tmp/ipv6-only-evidence bash test/ipv6-only-netns.sh
```

The authoritative CI job requires packet capture (`REQUIRE_CAPTURE=1`) and installs tcpdump from
the distribution source in a separate dependency-preparation step when it is absent. Local
developer runs may leave capture optional, but must not report a skip as capture evidence.

Candidate-package mode checks the exact integration `.deb` hash, extracts it, and executes the
packaged reconciler/address helper (N6-R-P). It does not qualify the MIPS kernel module or hardware.
`scripts/validate-ipv6-qualification-evidence.py` is the candidate-bound evidence validator;
`test/unit-ipv6-evidence.sh` provides its positive/negative fixtures.

If the local host cannot grant `CAP_NET_ADMIN`, use a privileged container or record the validation
as pending. A missing privilege must not be reported as a pass.

For changes that affect packaging or releases, run the canonical build and validation from a clean
tree:

```bash
./scripts/build-reproducible.sh --output-dir /tmp/edgeos-vxlan-build
./scripts/validate-release.sh /tmp/edgeos-vxlan-build
```

Reproducibility, package contents and provenance are release properties. Do not change
`SOURCE_DATE_EPOCH`, archive ordering, dependency pins or the package payload to make a test pass
without documenting the reason.

Published releases are immutable. A canonical rebuild is expected to have a different package
identity from a historical release whose mtimes were not normalized; do not describe a canonical
hash as matching a published hash without a member-level comparison. Distinguish:

1. integrity of the published artifacts;
2. repeatability/reproducibility of independent canonical builds;
3. payload equivalence between revisions;
4. byte-for-byte equality with a historical published release.

The v0.3.0 reconciliation is recorded in
[`docs/ipv6-only-qualification-evidence.md`](docs/ipv6-only-qualification-evidence.md#51-package-integrity-reconciliation).

## 5. CI trust boundaries

* Untrusted pull-request code must not run with `CAP_NET_ADMIN`, repository secrets or write
  credentials. Privileged namespace jobs are guarded by `if: github.event_name != 'pull_request'`.
* Repository enforcement matches this trust boundary: `main` requires pull requests and the three
  PR checks, merge commits only, up-to-date branches, and no force-push or deletion. The privileged
  jobs are not PR-required; they must be green after merge before a release candidate is dispatched.
  See [`docs/repository-governance.md`](docs/repository-governance.md).
* Do not use `pull_request_target` to execute untrusted code. Do not add workflow permissions
  without a documented technical justification; the default is `contents: read`.
* Pin third-party actions by commit SHA, with a version comment.
* Keep dependency acquisition separate from isolated dataplane execution. Prefer the runner's
  preinstalled tools. When a package is needed, use `scripts/apt-update-ubuntu-only.sh` for the
  distribution source and do not disable signature or TLS verification.
* Do not hide infrastructure failures with unconditional retries or `|| true`. Distinguish a
  product regression, a missing privilege, an unsupported platform and an external-service failure.
* A test that could not execute must be reported as skipped/unsupported/blocked, not passed. A
  required capture that fails is a failure, not a skip.
* Keep development, qualification and publication separate. A qualification job does not publish;
  publication gates consume qualification evidence. The trusted release lifecycle owns `ci.yml`
  and `release.yml`. Two qualification paths exist and must not be conflated:
  `ci.yml`'s `ipv6-only` job qualifies a non-release CI package by the same-run artifact
  ID/digest; `release.yml` qualifies the exact release candidate (build → read-only privileged
  qualification → finalize/attest) and binds the four checks to the candidate manifest and
  `build.identity`. `validate-candidate.sh` and `check-release-gates.sh --candidate-dir` fail
  closed on missing, altered or unbound evidence. Do not modify publication policy as part of a
  qualification change. See
  [`docs/release-candidate-ipv6-qualification.md`](docs/release-candidate-ipv6-qualification.md)
  and [`docs/ipv6-only-qualification-ci-integration.md`](docs/ipv6-only-qualification-ci-integration.md).

## 6. Production infrastructure safety

The project has one physical ER-X, and it is the maintainer's production home router. Unless the
maintainer explicitly authorizes a hardware session:

* do not SSH into it;
* do not install packages, change configuration, routes, firewall, kernel modules or startup;
* do not create VXLAN interfaces;
* do not reboot it;
* do not use live credentials or production configuration as test fixtures;
* do not interfere with its IPv6 tunnel or concurrent EdgeOS work.

Namespace, container, emulated-engine and off-device tests are the default. Record a hardware
limitation instead of weakening a requirement.

## 7. Branches, commits and review

* Work on a dedicated branch. `main` is protected: changes must arrive through a pull request with
  the required checks, merge commits only, and no force-push or branch deletion. Do not merge into
  `main`, tag, publish a release or modify release assets unless explicitly authorized.
* Keep commits logical and reviewable: test infrastructure, CI, documentation, inventory, and
  instructions are separate where practical.
* Do not mix unrelated refactors into a feature commit. Remove imports/variables your change made
  unused; leave pre-existing dead code alone.
* Run an independent review pass for network isolation, CI security and qualification-accuracy
  changes when the environment provides one.
* Security-sensitive changes (workflows, release policy, candidate construction, evidence
  validators, the qualification harness and these instructions) require explicit maintainer review
  in the pull request; see
  [`docs/repository-governance.md`](docs/repository-governance.md#10-maintainer-review-policy-for-security-sensitive-changes).
* Documentation and evidence records also enter `main` through a pull request; direct-to-`main`
  evidence commits are no longer permitted by repository settings.
* Before declaring a branch ready, inspect the full diff, the working-tree status and the final
  commit list. Do not push or open a pull request without explicit authorization. Note untracked
  files separately; a clean tracked tree is not the same as a directory with no untracked files.
* Do not modify another agent's branch or independently redesign the trusted release lifecycle.
  Document proposed integration contracts for maintainer review.

## 8. Documentation and history

* Update the current guide when behavior, evidence or CI changes. Keep one canonical source per
  claim: deployment for configuration, architecture for the layer model/MTU, native-firewall for
  firewall semantics, interface-lifecycle for reconciliation, kernel-provenance for modules/build,
  and the support matrix for validation status. Repository settings are canonical in
  [`docs/repository-governance.md`](docs/repository-governance.md).
* Do not rewrite historical release or qualification records. A later result is recorded in a new
  record and linked from the current matrix; the old record remains true for its date.
* When adding a claim, state the evidence class and the level (A–D). When a limitation is known,
  keep it visible in the current docs and in `docs/engineering-backlog.md`.
* Keep documentation examples standards-aligned and IPv6-first, with complete IPv4 examples where
  interoperability requires them.

## 9. Security and supply chain

* Do not commit secrets, tokens, private keys, production addresses or live credentials.
* Do not disable checksum verification, package signature verification, TLS validation or the
  release pin checks.
* Treat downloaded assets, tagged source and workflow inputs as untrusted data. Do not execute
  downloaded packages or untrusted PR code in a privileged job.
* Preserve the release trust boundary: release events verify published assets with validation
  logic from the trusted default branch; they do not execute tagged source as part of validation.

## 10. Where to look

* `docs/architecture.md` — layers, endpoint rules, MTU, standards.
* `docs/deployment.md` — deployment scenarios and operations.
* `docs/address-family-support-matrix.md` — evidence by combination.
* `docs/ipv6-only-qualification.md` — Level A–D model, Level B isolation contract, threat model.
* `docs/ipv4-dependency-inventory.md` — IPv4 assumptions and external limitations.
* `docs/engineering-backlog.md` — open engineering work.
* `docs/kernel-provenance.md` — module provenance and reproducible build.
* `docs/native-firewall.md` and `docs/interface-lifecycle.md` — product behavior.
