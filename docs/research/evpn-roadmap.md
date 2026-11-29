# EVPN/VXLAN research roadmap after Phase I

**Status:** proposal, 2026-11-29.
**Basis:** [`evpn-kernel-capabilities.md`](evpn-kernel-capabilities.md), base `9414cd1e71f4923a6b784e888134aa1f9eedd0ba`.
**Authorized now:** Phase I and the limited Phase II dataplane proof of concept recorded on `research/evpn-kernel-capabilities`.
**Not authorized by this proposal:** Phase III execution, ER-X hardware access, FRR installation on production, product template/reconciler changes, CI/release changes.

**Execution status (2026-11-29):** Phase II and a limited Phase III were executed on
`research/ipv6-evpn-reference`; see [`evpn-reference-fabric.md`](evpn-reference-fabric.md). Phase IV
was executed on `research/frr-mips-feasibility`; see
[`frr-mips-feasibility.md`](frr-mips-feasibility.md). The three-VTEP FRR fabric, GoBGP
interoperability control and the MIPS build/runtime work are complete within their recorded evidence
boundaries. No control-plane placement is selected. The former MIPS blocker is resolved: FRR 10.7.1
builds with vtysh, targets the EdgeOS o32/MIPS32r2/FPXX ABI, loads through the EdgeOS 3.0.1
loader/libc, and MIPS bgpd exchanges IPv6 BGP and EVPN type 2/3 routes with native FRR and GoBGP
under qemu in isolated namespaces. No target-kernel or ER-X hardware result exists; VNI import, FDB
programming and forwarding remain unqualified. The external-interface assessment still does not find
a viable option C that relies only on the investigated FRR 10.7.1 interfaces (FPM, `dplane_fpm_nl`,
ZAPI) without a custom agent; this is scoped to those interfaces and versions, not a claim that every
possible external architecture is impossible. This proposal's phase boundaries otherwise remain as
written.

**Physical Phase V (2026-11-29):** Phase V was executed on `research/physical-erx-evpn`; see
[`evpn-physical-erx.md`](evpn-physical-erx.md). The physical ER-X ran native MIPS FRR 10.7.1,
established IPv6 BGP EVPN with a separate FRR 10.7.1 reference VTEP on a separate host (the same
FRR implementation, not an independent EVPN protocol implementation), originated and received
type 3, type 2 MAC-only and type 2 MAC/IP routes, programmed the vendor 4.14 VXLAN/bridge FDB
(remote MAC, all-zero flood, master/self), and forwarded tenant IPv6
ND/ICMP/TCP/UDP/multicast/broadcast over VNI 5001 with 0% loss on the tested flows. This is H
evidence, Level A with IPv4 management connectivity (SSH), in
one isolated namespace with one physical ER-X, one L2VNI and one reference VTEP. It is not a product/reconciler/
package qualification. The accepted `--disable-mgmtd` build exhibits a persistent northbound
notification loop on the target (~13% CPU, ~38 KB/s log, 25.5 MB in ~11 min) and is explicitly
unsuitable for unbounded operation; the mgmtd+zebra stack remains blocked by the unaligned
`mgmt_msg_hdr` SIGBUS, an explicit engineering blocker. The RSS/PSS measurements are no-MGMTd only
and are not a complete MGMTd-enabled resource qualification. The
primary next step is the alignment correction plus a runtime-qualified mgmtd build, then a second
reference VTEP/mobility/route-churn run and a target capture mechanism. No stable management or
production configuration is claimed.

## 1. Decision

Proceed with Phase II (control-plane/dataplane integration in the lab) and prepare Phase III (external VTEP interoperability) for separate authorization.

The first architecture is deliberately narrow:

* traditional VXLAN interface per L2VNI;
* one Linux bridge per L2VNI;
* IPv6 local VTEP address; no fixed remote; no underlay multicast group;
* head-end replication via the all-zero FDB entry;
* FRR type 2/3 as the only control plane;
* single-homed endpoints;
* no IRB/L3VNI, no type 5, no anycast gateway, no EVPN multihoming, no SVD, no hardware offload.

The target kernel source supports every primitive in that list. The unresolved questions are the control-plane placement/integration, the ER-X resource/coexistence model and physical qualification — not the basic L2 FDB semantics. This roadmap does **not** select native FRR, isolated FRR, or external control plus a local agent.

## 2. Phase II — FRR EVPN integration in a lab

### Goal

Show that a pinned FRR build can drive the three-VTEP topology through real BGP EVPN type 2/3 routes, with the same FDB state and traffic behavior as the manual harness. The lab's x86_64 execution is a reference environment, not a control-plane placement decision for the ER-X.

### Reference version

Use **FRR 10.6.2** for the first repetition of the 10.6 IPv6-VTEP work; diff the relevant paths against 10.6.0 (`3fcbae55ef03cd1786aaa027668f92368fd877ef`) and the current 10.7.1 before starting. Record the exact tag and commit. Do not use a rolling branch.

### Tasks

1. **Build a reproducible FRR lab image.** Pin the FRR tag, libyang version, compiler and container base. Record the artifact digest. Use an off-device x86_64 container for the Phase II reference experiment; do not treat that as the ER-X placement decision or cross-compile for MIPS yet.
2. **Three VTEPs, one L2VNI.** Reuse the addressing and namespace topology from `test/research/vxlan-multipoint.sh`. Use one VXLAN device per VTEP, no fixed remote, IPv6 local VTEP, `nolearning`, bridge port `learning off`.
3. **BGP transport.** Establish an IPv6 BGP session between the three FRR instances. Keep the BGP Identifier a 32-bit unique value; do not infer IPv4 connectivity from its dotted-decimal display.
4. **Type 3 / head-end replication.** Verify that each VTEP advertises its type 3 route with a 16-octet Originating Router's IP and a VNI in the PMSI label field. Verify that receiving VTEPs program exactly one all-zero FDB destination per remote VTEP, with no duplicate destination.
5. **Type 2 / known unicast.** Verify local MAC/IP advertisement, remote MAC installation through Zebra, and known-unicast delivery. Capture the `RTM_NEWNEIGH` bridge+self request or the resulting FDB state.
6. **Withdrawal and mobility.** Withdraw a type 2 route and verify the remote FDB entry disappears. Move an endpoint between VTEPs and verify that the old destination is removed, the new one installed, and traffic follows the new VTEP. This is the control-plane version of the manual MAC-mobility experiment.
7. **Failure and restart.** Restart a VTEP's FRR/Zebra process and a VXLAN interface. Verify reconciliation: no stale remote MAC, no duplicate flood destination, and no persistent partial bridge/self state. Include a negative test for the target's partial-programming behavior where bridge master add succeeds and VXLAN self add fails.
8. **Kernel-contract check.** Record which netlink attributes FRR sends and which the kernel ignores (`NDA_PROTOCOL`, `NDA_FDB_EXT_ATTRS`, `NDA_EXT_FLAGS`, `NDA_NH_ID`). Verify that normal remote MACs and flood entries still install. Do not claim sticky MAC support: the target accepts the `NUD_REACHABLE|NUD_NOARP` state but lacks `NTF_STICKY` enforcement, so a sticky entry may migrate.
9. **Resource measurement (host only).** Measure RSS and binary/flash footprint of the FRR build used in the lab. Label it x86_64 reference data, not ER-X evidence. Use it only to bound the later native-port decision.

### Phase II gates

* exact FRR tag/commit and build inputs recorded;
* BGP IPv6 session up and type 2/3 routes observed;
* FDB state matches the manual harness, including one all-zero destination per remote VTEP;
* traffic tests: known unicast, BUM, ND, multicast, withdrawal, mobility, restart;
* negative controls: missing flood destination, stale FDB, VNI mismatch, duplicate destination, no IPv4 underlay;
* no product repository file changed outside the research branch;
* evidence classified as `N`/`N6`; no hardware claim;
* placement alternatives A/B/C are measured or explicitly deferred, not silently selected.

## 3. Phase III — external VTEP interoperability

Phase III is separately authorized. The goal is to replace one lab VTEP with an independent implementation and prove that the wire format and FDB contract are not an artifact of one FRR instance.

### Tasks

1. Use an external Linux/FRR VTEP (different host or container) with an IPv6 underlay and a 16-octet IPv6 VTEP next hop.
2. Verify type 3 interoperability: 4- and 16-octet Originating Router's IP, Ethernet Tag zero for VLAN-based service, VNI in the PMSI label field, and the BGP Encapsulation Extended Community.
3. Verify type 2 interoperability: MAC-only and MAC/IP routes, RD/RT handling, VNI in Label1, withdrawal and MAC mobility.
4. Verify outer IPv6 source/destination, UDP 4789, VNI, and inner Ethernet forwarding with captures on both sides.
5. Run the same negative controls and a restart/reconciliation test.
6. Record the exact external implementation, version, configuration and address plan.

### Phase III gates

* two independent control-plane implementations exchange type 2/3 routes;
* IPv6 VTEP next hop and IPv6 outer encapsulation observed on the wire;
* FDB and traffic behavior match the reference experiment;
* no hardware, production or release change;
* evidence classified and reproducible.

## 4. Later phases (not authorized here)

* **Phase IV:** full BGP EVPN/FRR feature assessment (route reflection, policy, multihoming, proxy ARP/ND).
* **Phase V:** physical ER-X implementation and performance qualification, including module load, MIPS RSS, forwarding rate, MTU and hardware behavior.
* **Phase VI:** L3VNI/IRB, type 5, anycast gateways, multihoming and neighbor suppression. The 4.14 source contains VRF, but the shipped configuration disables `CONFIG_NET_VRF`; bridge-port neighbor suppression has no handler. Either feature would require a kernel rebuild or a different dataplane design; do not schedule it before Phase V.

## 5. Open engineering decisions

1. **Control-plane placement: native FRR, isolated FRR, or external control plus local agent.** These remain alternatives; none is selected. The target's shipped configuration has no `CONFIG_NET_VRF` (although the source has VRF), and EdgeOS already owns routes/FDB.

   * **Native FRR (A)** uses FRR's existing EVPN/Zebra dataplane interfaces and needs no custom agent, but requires a measured MIPS build, libyang, RSS/flash and an EdgeOS coexistence design.
   * **Isolated FRR (B)** avoids a custom agent but still needs an ownership boundary and packaging/lifecycle design.
   * **External control plus local agent (C)** preserves the EdgeOS routing stack but adds local-MAC-learning ownership, FDB notification/add/replace/delete synchronization, type 2/3 withdrawal and reconnect replay, agent/FRR restart resynchronization, partial `master self` failure recovery, interface delete/recreate handling, ageing/stale-entry cleanup, and dual-writer protection. These are design and test obligations, not incidental glue.

   Selection is gated on measured embedded build/resource data and a demonstrated synchronization/failure-recovery design. The Phase II lab should measure the alternatives; it should not encode C as the default.
2. **FDB ownership.** A control plane, an operator, and EdgeOS must not independently add/replace the same bridge/VXLAN FDB entries. Record which component owns local MAC learning, remote MAC state and flood lists.
3. **Partial programming.** A combined `master self` request can leave a bridge entry if the VXLAN half fails. The agent/Zebra reconciliation must dump and repair state after errors, interface deletion and restart.
4. **Sticky MAC.** Do not include sticky MAC in the initial feature set. The target lacks `NTF_STICKY` enforcement; a sticky entry can install but may migrate. A later backport or a control-plane policy is required.
5. **SVD.** Keep one device per VNI. The target's `COLLECT_METADATA` path is not a qualification of FRR's SVD behavior.
6. **Underlay multicast.** Keep head-end replication. The target has IPv6 multicast support, but using it would add PIM/MLD and failure modes outside the initial architecture.

## 6. Evidence and repository discipline

* Research harness: `test/research/vxlan-multipoint.sh`.
* Phase I record and evidence: `docs/research/evpn-kernel-capabilities.md`, `docs/research/evidence/evpn-*`.
* Any Phase II/III work stays on a research branch until the maintainer authorizes promotion.
* No production ER-X access, configuration, package installation, template/reconciler change, CI/release change or release asset change is implied by this roadmap.
* Every future claim must state the evidence class (`I`, `A`, `N`, `N6`, `N6-R`, `H`, `L`, `—`) and the level (A–D) where IPv6-only is claimed.

## 7. Phase IV MIPS feasibility — executed

**Native MIPS FRR execution and resource characterization** was executed on
`research/frr-mips-feasibility`; see [`frr-mips-feasibility.md`](frr-mips-feasibility.md). The gates
were:

1. `--disable-vtysh`: reproduced; it is a broken upstream configuration. Enabling vtysh and
   cross-building ncurses/readline resolves it without an FRR source patch. **Completed.**
2. `bgpd`/`zebra`/`vtysh` produced; `NEEDED` libraries resolved through the EdgeOS loader; highest
   required `GLIBC_*` is `GLIBC_2.19` against target glibc 2.24. **Completed.**
3. ELF loading, daemon startup, ZAPI/VTY sockets, IPv6 BGP and EVPN type 2/3 reception/withdrawal were
   demonstrated under qemu-user with the EdgeOS userspace loader/libc. This is not target-kernel or
   hardware evidence. **Completed within that boundary.**
4. Native RSS/PSS, flash, startup time and coexistence with EdgeOS `nsm`/`ribd`/Quagga remain
   unmeasured and require a separately authorized hardware session. **Pending.**
5. The VXLAN/bridge/FDB ownership boundary and restart/partial-programming reconciliation are not yet
   demonstrated; a dedicated network namespace is the recommended first architecture. **Pending.**

The measured build is viable at the protocol level, but no production claim is made. Option B
(dedicated network namespace) is the recommended next qualification path; option A requires a
demonstrated ownership boundary; option C using only the investigated existing interfaces is not
viable without a custom agent; option D remains a substantial new dataplane implementation.

**Follow-up (2026-11-29):** [`frr-mips-mgmtd-followup.md`](frr-mips-mgmtd-followup.md) records the
MGMTd investigation. `mgmtd` is built unconditionally in FRR 10.7.1; `--disable-mgmtd` only gates the
test-client path. The coherent mgmtd+zebra stack is blocked by a demonstrated unaligned 32-bit header
store at `lib/mgmt_msg.c:330` (SIGBUS on strict-alignment MIPS; native x86 is healthy). mgmtd alone is
stable; the accepted no-mgmtd baseline remains the operational off-device baseline. The mgmtd-enabled
minimal stripped deployment is 20,181,074 bytes (5,924,302 compressed), and the revised Phase V gates
are H0-H7 in the follow-up document.

## 8. Phase V physical ER-X — executed

**Physical ER-X IPv6 EVPN** was executed on `research/physical-erx-evpn`; see
[`evpn-physical-erx.md`](evpn-physical-erx.md) and the sanitized evidence under
[`evidence/evpn-physical-erx/`](evidence/evpn-physical-erx/README.md). This phase was separately
authorized by the maintainer; the original proposal's authorization boundary remains as written for
the product and release scope.

| Gate | Content and result |
|---|---|
| H0 | Device/firmware/ABI/resource baseline; production config backed up and hash-verified; production routing/BGP/Route64/firewall captured privately. **PASS** |
| H1 | Accepted Phase IV archive reused (SHA-256 `47da51f4…`, 5,673,121 bytes; 60 files/15 symlinks); hashes verified on NAND; native loader/libc execution. **PASS** |
| H2 | Namespace, veth, bridge, VXLAN, IPv6 underlay/tenant and AF_BRIDGE FDB capability verified; macvlan on the production VLAN moved into the research namespace. **PASS** |
| H3 | zebra/bgpd/vtysh, ZAPI, VNI 5001 and local type 3 route operational; clean TERM shutdown. The `--disable-mgmtd` northbound loop is persistent (28,364 errors/173 s; ~13% CPU; ~38 KB/s log); the configuration is explicitly unsuitable for unbounded operation, so only bounded research runs. **PASS within the bounded-management limitation** |
| H4 | IPv6 BGP EVPN Established with a separate FRR 10.7.1 VTEP on a separate host (same implementation); type 3, type 2 MAC-only and type 2 MAC/IP originated/received with IPv6 next hops, RT 65010:5001 and ET:8; per-side origination/reception table in the record; withdrawal and recovery. **PASS** |
| H5 | Vendor 4.14 kernel FDB programmed with remote tenant MAC, all-zero flood and master/self entries; decoded `RTM_NEWNEIGH`/`RTM_DELNEIGH` evidence; no manual remote FDB. **PASS** |
| H5b | Tenant IPv6 ND, known unicast, unknown-unicast/ARP, broadcast, IPv6 multicast, TCP and UDP forwarded over VNI 5001 with 0% loss on the tested flows; reference-side IPv6 VXLAN capture; no ER-X-side capture. **PASS** |
| H6 | Native no-MGMTd RSS/PSS, CPU, memory, NAND and log behavior measured; not a complete MGMTd-enabled resource qualification; 192 MB per-daemon cap is containment, not aggregate; stop thresholds established; no saturation. **PASS** |
| H7 | Experimental namespace/interfaces/staging/reference container removed; production config, routing, BGP, Route64, policy and firewall verified unchanged. **PASS** |

The physical result is H evidence at Level A (IPv6 dataplane over dual-stack infrastructure, with
IPv4 management/SSH; one physical ER-X, one L2VNI and one reference VTEP; both VTEPs FRR 10.7.1,
not a cross-implementation result). It is not a product/reconciler/package qualification and not a
stable production daemon configuration. The RSS/PSS are no-MGMTd only; the 192 MB per-daemon cap
is containment, not an aggregate budget for the 253 MB/256 MB device; the mgmtd `mgmt_msg_hdr`
SIGBUS remains an explicit engineering blocker. The primary next assignment is the alignment
correction plus a runtime-qualified mgmtd build; then a second reference VTEP/mobility/route-churn
run and a target capture mechanism. See the record for the full limitation list, including the
no-MGMTd loop, RTNLGRP_TUNNEL/BRVLAN EINVAL, absent ethtool NETLINK_GENERIC, all-device AF_BRIDGE
dump EINVAL, `ip -f bridge neigh del` MAC syntax, AF_PACKET macvlan capture limitation, one
non-fatal `RTM_DELNEIGH` ENOENT, and 15 TX drops on `vxe5` (aggregate counter; relationship to
tested flows unknown).
