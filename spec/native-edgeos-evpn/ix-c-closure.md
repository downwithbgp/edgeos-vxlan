# Phase IX-C implementation closure (review-corrected)

Status: in progress. This is the implementation plan for the closure assignment on
`feat/native-edgeos-evpn` (draft PR #24). It is not a completion claim.

## 1. Preserve

Keep the four-package architecture, exact FRR runtime pin, EdgeOS configuration model, two-site and
three-site/RR evidence, native FRR MAC Mobility behavior, static VXLAN compatibility, package/release
boundaries and original limitation records. No rewrite, no feature expansion.

## 2. IPv6 unicast AF — eliminate the unnecessary auxiliary AF

Evidence from the native FRR 10.7.1 reference (this session):

- EVPN-only and EVPN+IPv6-unicast configs both make `bgpd -C` assert in
  `bgp_keepalives_off()` at neighbor activation. The assertion is a nondeterministic dry-run parser
  artifact (already recorded in `docs/research/evpn-physical-erx.md:148-151`; qualified research
  configs under `test/research/evpn-configs/` are EVPN-only).
- Full `mgmtd`/`zebra`/`bgpd` startup establishes the BGP session in **both** variants.

Implementation: remove the auxiliary IPv6 unicast AF from `evpn_frr_generate`; generate the EVPN AF
only. Keep the reduced `bgpd -C` check (strip neighbor activation lines) plus the supervised startup
as the activation gate; a malformed activation line must end in `observed=failed` with the parse
diagnostic, not a degraded restart loop. Surface `EVPN_FRR_CHECK` in status or delete it. Update
`lab-rr.sh`, any IX-B qualification fixture that still generates the AF, and the docs.

Acceptance assertions:
- generated `bgpd.conf` has no `address-family ipv6 unicast`;
- both ends report IPv6 unicast neither advertised nor received in `show bgp neighbor <peer>`;
- `show bgp ipv6 unicast summary` is empty;
- `show ipv6 route bgp` inside `evpn0` is empty;
- EVPN type 2 and type 3 exchange and tenant forwarding pass in the two-site and three-site/RR labs.

Do not claim that connected/bridge routes in the namespace are absent; only BGP-learned IPv6 unicast
routes are asserted absent.

## 3. Bridge qualification record — schema 2, live-bound

Use a dedicated gate-schema constant (do not bump `EVPN_SCHEMA`, which is the desired-state schema).

Required keys, exactly once each:
- `schema=2`
- `platform-profile` (must equal the compiled profile and live platform)
- `firmware-identity` (live `/etc/version`)
- `kernel-identity` (live `uname -r`)
- `kernel-build` (live `uname -v`; stable build identity)
- `bridge-engine-identity` (canonical digest over the vendor bridge artifacts and/or module; one key,
  no `and/or`)
- `config-engine-version` (`vyatta-cfg`/`libvyatta-cfg1` version; bind both packages)
- `procedure-version` (IX-D1 procedure identifier)
- `evidence-path` and `evidence-sha256` (regular file under `/etc/edgeos-evpn/evidence/`; reject
  `..`, escapes, other filesystems, oversized files, symlinks; directory root-owned and not
  group/world-writable)
- `evidence-class=H`, `result=pass`
- `qualified-at` (accepted; not security-bearing)
- `record` (accepted as the human evidence reference; not security-bearing)

Validation compares each identity to the **live value** at activation and to package-compiled
expectations. Missing, malformed, duplicate, unknown, mismatched, symlinked, unsafe-owned or
unsafe-mode records are invalid. Schema 1 is invalid. No package-generated success record. Ownership
and mode checks are unconditional; `EVPN_BRIDGE_GATE_FILE`, `EVPN_PLATFORM_PROFILE` and identity
fixtures are test-mode-only. No production environment override. Preserve status, teardown, disable,
quiesce and removal when the gate is invalid/absent. Test-only fixture values are guarded by
`EVPN_TEST_MODE`.

Update `lib.sh` and `lab-site.sh` fixtures; add positive and negative unit cases for every rejection
class. A gate-record replacement while an instance is running must block activation but not
teardown/disable/status/removal.

## 4. Critical failure injection — production paths, deterministic

Fix the lab first: close fds 8 and 9 on the fake `setsid` launch so the long-lived hold helper does
not retain the reconciler lock; use per-apply markers (`apply.N.rc`) so a second reconcile is
possible. Add the second-apply-while-active case as the lock-inheritance test.

Use real namespaces/containers for network faults and narrow adapters only for deterministic partial
failures. Add a test-mode-only time scale (inert unless `EVPN_TEST_MODE=1`) and record one run at
real constants. Label every case real-kernel vs mocked.

Cases: namespace add failure; partial veth; host veth created/peer missing; partial VXLAN;
bridge-attach failure; namespace disappearance; interrupted mutation; stale-generation takeover;
watchdog expiry during mutation; watchdog terminated before the next mutation; partial compensation;
failed rollback; controller termination; supervisor exit with live children; mgmtd/zebra/bgpd
termination; restart exhaustion; disable while degraded; remote peer loss; corrupted runtime payload;
active package transaction marker; incompatible runtime; duplicate instance; refused removal;
gate-record mutation while running; malformed activation line.

Each case records initial state, injected fault, expected/executed behavior, authorization state,
recovery/compensation, final inventory, final status, unrelated-resource preservation and
PASS/FAIL/BLOCKED. VIII-B: kill the recorded watchdog, next apply exits non-zero with "watchdog is
not alive"; inventory/namespace/tenant bridge unchanged. Failed rollback: state `failed/failed`,
auth `revoked`, last-good not updated — never `restored`.

## 5. Runtime hold lifetime

Mark each bullet implement vs verify. Actual subprocess tests with the qualified helper: hold covers
all managed daemon lifetimes; unexpected supervisor exit does not release protection while children
live; a second instance cannot adopt the same owned paths; stop/cleanup remain possible; runtime
replacement is refused while protected children remain; inherited descriptors do not hold the
reconciliation lock (second-apply lab); daemon/watchdog exit cannot silently authorize mutations.
Preserve the IX-B contract; escalate a helper defect rather than silently modifying it.

## 6. Multi-VNI N6-R qualification

Extend the lab to two bridges, two tenant namespaces and a two-VNI desired-state fixture. Distinct
VNIs, RDs, RTs and tenant bridges. Assert correct local/remote FDB, forwarding within each tenant,
**failed** forwarding between tenants using a VNI/RT the peer does not import or an address only on
the local tenant (bounded `-c 3 -W 1`, 100% loss), no cross-VNI remote MAC, individual VNI removal,
surviving VNI continues, VTEP withdrawal/recovery, dynamic remote FDB cleanup. Real tenant traffic;
no manual remote FDB. Competing MAC only where practical; record N6-R boundary and no physical MAC
Mobility claim.

## 7. Exact four-package candidate

Bump the EVPN package version (the payload and gate schema change) and update the changelog. Keep
the static and runtime pins unchanged. Create a new immutable-by-convention local candidate
directory outside the repo with the exact four packages, manifest, source/build identities,
dependency closure, filenames, installed sizes, `SHA256SUMS` and corresponding-source references.
Use the qualified runtime `a88bc351…`; do not use `565fb7d…`. New candidate identity; do not
overwrite. Do not publish.

## 8. Service-manager/boot

Only with suitable fixtures. Distinguish unit syntax, native-reference supervision, actual
systemd-232 execution and EdgeOS boot. Record genuine IX-D gates; do not manufacture a target rootfs.

## 9. Final validation

Two independent EVPN builds; compare full SHA-256; bind to committed package-affecting source. Run
the complete regression, new failure-injection suite, AF-removal/policy tests, qualification-record
tests, runtime lifecycle tests, two-site, three-site/RR, multi-VNI, package validation, ShellCheck,
syntax checks, `git diff --check` and evidence checksums. Decide and document whether the new
failure-injection suite joins the counted `packages/edgeos-evpn/test/run.sh` (preferred) or is
environment-gated; no undefined pass/fail. Verify static VXLAN packages byte-identical and the FRR
runtime unchanged. Review the commit range for sensitive material. Do not alter governance, mandatory
CI or release infrastructure.

## 10. Closure and PR

Update PR #24 with corrected commits and evidence; keep it draft until closure criteria are met or
the maintainer accepts remaining limitations. Do not create a separate PR, mark ready, merge, tag or
publish.
