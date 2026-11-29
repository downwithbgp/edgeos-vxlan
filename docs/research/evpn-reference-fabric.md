# IPv6 BGP EVPN reference fabric: FRR, GoBGP interop and MIPS feasibility

**Status:** research complete, 2026-11-29; accepted for integration.
**Review status:** final technical-review corrections applied on top of the reviewed `8b0e622`.
**Branch:** `research/ipv6-evpn-reference` (base `main` `0732df8`).
**Evidence class:** **N6** for the namespace fabric, **I** for target-source compatibility,
**N6** for the GoBGP interoperability control, **A** for the MIPS cross-build spike, **I** for the
target-source ABI comparison. **No H evidence.**
**IPv6-only level:** **B** (isolated IPv6-only workloads on a dual-stack runner). Not level C or D.

This record executes the Phase II/III assignment: a three-VTEP IPv6-only BGP EVPN fabric driven by
FRRouting, an independent GoBGP control-plane interoperability control, a bounded MIPS cross-build
spike, and an evidence-based disposition of the EdgeOS control-plane placement alternatives.

The primary milestone is met: remote MAC and head-end-replication state is programmed dynamically by
FRR from EVPN type 2/3 routes, with BGP/Zebra/netlink/dataplane correlation. The secondary milestone
is a qualified recommendation, not a selection: native or isolated FRR remains the smallest
maintainable architecture **if** the MIPS build blocker and the EdgeOS ownership boundary are
resolved; an external dataplane using only the investigated existing FRR 10.7.1 interfaces is not
viable without a custom agent. That conclusion is scoped to those interfaces and versions, not to every
possible external architecture.

## 1. Scope, evidence and non-claims

Authorized and executed: off-device FRR research, isolated namespace experiments, a local source
build in a pinned container, BGP/tshark and netlink/strace instrumentation, a bounded MIPS
cross-compilation spike, a GoBGP interoperability control, research documentation and local commits.

Not done and not claimed:

* no production ER-X access, configuration, package installation or routing change;
* no target-kernel runtime, no 4.14 `bridge`/FRR execution, no hardware forwarding;
* no product userspace, template, installer, kernel-module, CI, release or repository-setting change;
* no custom remote dataplane agent;
* no full independent VTEP implementation: the GoBGP control plane is independent, but VTEP D's
  dataplane is plain Linux with manual FDB entries;
* no EVPN multihoming, VRF/L3VNI, type 5, anycast gateway, neighbor suppression, sticky-MAC
  enforcement, single-VXLAN-device architecture or hardware offload.

A namespace result is not hardware qualification. The evidence boundary is:

| Claim | Evidence in this record | Not evidence for |
|---|---|---|
| FRR 10.7.1 drives a three-VTEP EVPN fabric on Linux 6.8 | N6 namespace run, 38 PASS | Target 4.14 kernel or ER-X forwarding |
| FRR's FDB netlink requests are source-compatible with 4.14.54-UBNT | I source analysis plus the observed requests | A 4.14 runtime pass |
| GoBGP 3.37.0 exchanges EVPN with FRR | N6 interop run, 19 PASS | A full independent VTEP implementation |
| pcre2/json-c/libyang cross-build and FRR configures for mipsel | A build steps, 7 PASS | A compiled or executed FRR daemon |

`INFO` entries are observations, not passes: T37 records the absence of a graceful-restart capability
and T38 records x86_64 resource data. The MIPS 7 PASS are dependency/configure steps; no FRR daemon
binary was produced. The x86_64 FRR resource numbers in section 13 are reference data, not an ER-X
memory estimate.

## 2. Exact revisions and experimental environment

| Item | Value |
|---|---|
| Lab image | `evpn-frr-lab:10.7.1`, image ID `sha256:37a151e3cb4583125ca02d9b854b4ac03659603877ce606989df8f8b6092ed0e` |
| Base image | `ubuntu:24.04@sha256:562111b88caa79c71391c0c4d3c2114a7d5c35915c20561fd893cb1e07929e6b` |
| FRR | 10.7.1, tag `frr-10.7.1`, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` |
| libyang | 3.13.6, tag `v3.13.6`, commit `c2ddd01b9b810a30d6a7d6749a3bc9adeb7b01fb`, `ENABLE_LYD_PRIV=ON` |
| GoBGP | 3.37.0 (`gobgp`/`gobgpd`, built with Go 1.25.6) |
| Lab kernel | `6.8.0-149-generic` (x86_64) |
| iproute2 | 6.1.0 |
| tcpdump / tshark | 4.99.4 / 4.2.2 |
| Python | 3.12.3 |
| FRR configure | `--prefix=/usr --sysconfdir=/etc/frr --localstatedir=/var --sbindir=/usr/lib/frr --libdir=/usr/lib/x86_64-linux-gnu --enable-user=root --enable-group=root --disable-doc --disable-watchfrr --disable-mgmtd --disable-ospfapi --disable-ospfd --disable-ospf6d --disable-ripd --disable-ripngd --disable-isisd --disable-pimd --disable-pbrd --disable-nhrpd --disable-ldpd --disable-eigrpd --disable-babeld --disable-vrrpd --disable-bfdd --disable-pathd --disable-fabricd` |
| FRR linked libraries | `libfrr`, `libyang.so.3`, `libjson-c.so.5`, `libcap`, `libpcre2-8`, `libcrypt`, `libm` |
| MIPS cross environment | Debian 9.13, `mipsel-linux-gnu` GCC 6.3.0, glibc 2.24-10, cross kernel headers 4.9.25 |
| MIPS dependency sources | pcre2 10.42 (`c33b418e…`), json-c 0.12.1 (`989e09b9…`), libyang 3.13.6 (`5cd5018f…`) |

FRR 10.7.1 was selected over 10.6.2 because it is the current stable release and contains the 10.6
IPv6-VTEP work plus subsequent EVPN/VXLAN fixes (`zebra: add TUNNEL_CSUM to netlink EVPN DVNI IPv6
encode`, stale-interface fixes, EVPN route-validation fixes). The 10.6.2 tag was diffed against
10.7.1 before selection; the observed FDB netlink contract is the same for the operations used here.

The reproducible image build is
[`test/research/frr-lab/Dockerfile`](../../test/research/frr-lab/Dockerfile) and
[`build.sh`](../../test/research/frr-lab/build.sh). The exact identity report is recorded in the
research run environment; a copy of the relevant values is in
[`evidence/evpn-reference/run.env`](evidence/evpn-reference/run.env).

## 3. Reference topology

```
  ep-a --- vtep-a (FRR) ---\
  ep-b --- vtep-b (FRR) ---- rr (FRR route reflector, IPv6-only routed underlay)
  ep-c --- vtep-c (FRR) ---/
```

Every network object is in a private namespace; every FRR instance has an independent `-N` pathspace,
PID file, zserv socket and log. VNI 200 exists on vtep-a/vtep-b only as an isolation control.

| Layer | Addresses |
|---|---|
| Underlay links | vtep-a `2001:db8:1::a/64`, vtep-b `2001:db8:2::b/64`, vtep-c `2001:db8:3::c/64`; rr `2001:db8:1::1/64`, `2001:db8:2::1/64`, `2001:db8:3::1/64` |
| RR identity | loopback `2001:db8:ff:ff::1/128`; router ID `10.0.0.254` |
| VTEP identity | the underlay interface address is also the VXLAN local and BGP update source |
| BGP identifiers | `10.0.0.1`, `10.0.0.2`, `10.0.0.3`, `10.0.0.254`; these are 32-bit identifiers, not IPv4 connectivity |
| Overlay VNI 100 | `2001:db8:100::/64`; ep-a `::a`, ep-b `::b`, ep-c `::c` |
| Overlay VNI 200 | `2001:db8:200::/64`; ep-a2 `::a`, ep-b2 `::b` |
| Endpoint MACs | `02:00:00:00:00:0a`, `…:0b`, `…:0c`; VNI 200 `02:00:00:00:02:0a`, `…:2b` |

The only IPv4 address in any namespace is the automatic `127.0.0.1/8` on `lo`; no underlay, BGP
transport, VTEP or tenant address is IPv4. The harness asserts that no non-loopback IPv4 address or
route exists (`T00-ipv4-absence`).

Dataplane construction per VTEP:

* one traditional VXLAN device per L2VNI: fixed `id 100`, IPv6 `local <vtep>`, no remote, no
  multicast group, `dstport 4789`, `nolearning`;
* one bridge per L2VNI; the VXLAN port has bridge learning off; access ports learn endpoint MACs;
* bridge and L2 access ports have IPv6 disabled and the bridge has a unique MAC. This is required:
  if the bridge or access port inherits the endpoint MAC, the VTEP side generates the same EUI-64
  link-local address and the endpoint's DAD/ND fails (observed and fixed during harness bring-up);
* underlay MTU 1500, overlay MTU 1400 (IPv6 outer + UDP + VXLAN overhead, with margin). PMTUD
  behavior is inherited from the completed PMTUD research, not re-measured here.

Complete configurations are in
[`test/research/evpn-configs/`](../../test/research/evpn-configs/): `rr`, `vtep-a`, `vtep-b`,
`vtep-c`, plus the interop `interop-rr`, `interop-vtep-a` and `interop-gobgp` directories.

The harness is [`test/research/evpn-reference.sh`](../../test/research/evpn-reference.sh). It requires
the pinned image and a privileged container; it never touches the host network namespace.

## 4. Control plane

### 4.1 Sessions and route reflection

All four FRR routers are in AS 65000. The RR has three iBGP clients (`route-reflector-client`) and
uses its loopback as the session source. VTEPs use their underlay interface as `update-source`. The
RR adds `ORIGINATOR_ID` and `CLUSTER_LIST`; it does not replace the EVPN next hop. The type 2/3 next
hop observed at a remote VTEP is the originating VTEP's IPv6 address, not the RR's.

`advertise-all-vni` auto-derives the RD and RT per VNI. FRR's auto RD is `router-id:<vni-index>`:
the observed type 2/3 RD for VNI 100 is `10.0.0.1:2`, not `10.0.0.1:100`. The auto RT is
`65000:100` for VNI 100 and `65000:200` for VNI 200.

### 4.2 Type 3 and head-end replication

Each VTEP originates one type 3 route per local VNI with:

* Ethernet tag 0;
* a 16-octet Originating Router's IP (the IPv6 VTEP address);
* PMSI tunnel attribute, ingress replication, tunnel type 6 (VXLAN), label = VNI;
* RT `65000:<vni>` and the VXLAN encapsulation extended community (`ET:8`).

Receiving VTEPs install one all-zero FDB destination per remote VTEP in the VNI's VXLAN device. On
vtep-a, after vtep-b and vtep-c joined, the flood list contained exactly `2001:db8:2::b` and
`2001:db8:3::c`, with no duplicate. This is dynamic head-end replication membership; no manual flood
entry exists on the FRR VTEPs.

### 4.3 Type 2 and remote MAC programming

Local MAC learning on an access port causes Zebra to create a local MAC and bgpd to advertise a
type 2 route. The observed MAC-only route is:

```
[2]:[0]:[48]:[02:00:00:00:00:0a] RD 10.0.0.1:2
  next hop 2001:db8:1::a
  RT:65000:100 ET:8
```

This is **MAC-only** (`IP Length 0`): it does not demonstrate FRR's own MAC/IP advertisement or
ARP/ND synchronization. The GoBGP interoperability control did use a MAC/IP type 2
(`[2]:[0]:[48]:[MAC]:[128]:[IPv6]`); FRR imported it, which proves import of a MAC/IP route, not FRR's
local MAC/IP origination.

| Run | Type 2 form demonstrated | What it proves |
|---|---|---|
| FRR VTEP A/B/C | MAC-only `[2]:[0]:[48]:[MAC]` | local MAC learning, MAC advertisement/import, remote FDB programming |
| GoBGP VTEP D | MAC/IP `[2]:[0]:[48]:[MAC]:[128]:[IPv6]` | FRR imports a MAC/IP route; no FRR MAC/IP origination or neighbor synchronization |

Remote VTEPs install the MAC in the bridge and VXLAN FDB with the IPv6 VTEP destination. After all
three endpoints were learned, all six ordered VTEP pairs had the expected remote MAC entry
(`T08-remote-mac-programming`). VNI 200 routes are separate (`T22-vni2-control-plane`).

### 4.4 BGP UPDATE evidence

A tcpdump capture on vtep-a's underlay link was decoded with tshark. The decoded UPDATEs include:

```
EVPN NLRI: MAC Advertisement Route
  Route Type: MAC Advertisement Route (2)
  MAC Address: 02:00:00:00:00:0a
  Next hop: 2001:db8:1::a
  Route Target: 65000:100
EVPN NLRI: Inclusive Multicast Route
  Route Type: Inclusive Multicast Route (3)
  VNI: 100
  Next hop: 2001:db8:1::a
  Route Target: 65000:100
```

The full filtered decode is
[`evidence/evpn-reference/bgp/bgp-updates.txt`](evidence/evpn-reference/bgp/bgp-updates.txt). An
established BGP session alone was not treated as proof; the NLRI type, RD/RT, VNI, next-hop family
and PMSI/encapsulation were checked.

### 4.5 Global RIB versus VNI import

`show bgp l2vpn evpn route type 3` displays the **global EVPN RIB**, which can retain a route that is
not imported into a VNI. The incompatible-RT negative control in section 8 relies on this distinction:
the RT 65000:999 route remains visible in the global RIB, but no VNI flood list or MAC state appears.

## 5. Netlink and FDB programming

Zebra was traced with
`strace -f -e trace=sendmsg -xx -s 4096` inside vtep-a's namespace. The exact requests are in
[`evidence/evpn-reference/netlink/va-fdb-requests.txt`](evidence/evpn-reference/netlink/va-fdb-requests.txt).

Head-end replication append (VNI 100):

```
RTM_NEWNEIGH
  nlmsg_flags = NLM_F_REQUEST|NLM_F_CREATE|NLM_F_APPEND
  ndm_family  = AF_BRIDGE
  ndm_ifindex = vxlan100
  ndm_state   = NUD_NOARP|NUD_PERMANENT
  ndm_flags   = NTF_SELF
  NDA_PROTOCOL = 0xb (RTPROT_ZEBRA)
  NDA_LLADDR   = 00:00:00:00:00:00
  NDA_DST      = 2001:db8:2::b
  NDA_SRC_VNI  = 100
```

Remote MAC replace (VNI 100):

```
RTM_NEWNEIGH
  nlmsg_flags = NLM_F_REQUEST|NLM_F_REPLACE|NLM_F_CREATE
  ndm_family  = AF_BRIDGE
  ndm_ifindex = vxlan100
  ndm_state   = NUD_REACHABLE
  ndm_flags   = NTF_SELF|NTF_MASTER|NTF_EXT_LEARNED
  NDA_PROTOCOL = 0xb
  NDA_LLADDR   = 02:00:00:00:00:0b
  NDA_DST      = 2001:db8:2::b
  NDA_SRC_VNI  = 100
  NDA_MASTER   = br100
```

Withdrawal uses `RTM_DELNEIGH` with the same address/VNI attributes. FRR 10.7.1 sends
`NDA_SRC_VNI`, not `NDA_VNI`, for these operations; the VNI is also the VXLAN device's default VNI.

### 5.1 Target 4.14.54-UBNT compatibility of the observed operations

The target source analysis is in
[`evpn-kernel-capabilities.md`](evpn-kernel-capabilities.md). This table compares the **actual FRR
10.7.1 requests** with the exact target source paths.

| Observed FRR request | Target 4.14.54-UBNT | Result |
|---|---|---|
| `RTM_NEWNEIGH`, `NLM_F_APPEND`, all-zero MAC, `NUD_NOARP|NUD_PERMANENT`, `NTF_SELF`, IPv6 `NDA_DST`, `NDA_SRC_VNI=100` | `rtnl_fdb_add()` dispatches `NTF_SELF`; `vxlan_fdb_add()` accepts `NUD_PERMANENT`; `vxlan_fdb_append()`; `vxlan_fdb_parse()` reads `NDA_SRC_VNI` | **Compatible in source**; `src_vni` is set, the remote `vni` defaults to the device VNI |
| `RTM_NEWNEIGH`, `NLM_F_REPLACE|NLM_F_CREATE`, `NUD_REACHABLE`, `NTF_SELF|NTF_MASTER|NTF_EXT_LEARNED`, IPv6 `NDA_DST`, `NDA_SRC_VNI`, `NDA_MASTER` | `rtnl_fdb_add()` dispatches master then self; `br_fdb_external_learn_add()`; `vxlan_fdb_add()` accepts `NUD_REACHABLE`; `vxlan_fdb_replace()` | **Compatible in source** |
| `RTM_DELNEIGH` with `NDA_DST`/VNI | `rtnl_fdb_del()`; `vxlan_fdb_delete()` and per-destination delete | **Compatible in source** |
| `NDA_MASTER` | Defined in 4.14 (value 9), but `rtnl_fdb_add()` does not parse it; the bridge port is identified by `ndm_ifindex` | **Ignored, not required** |
| `NDA_PROTOCOL` | Not defined in 4.14; it is value 12, above 4.14 `NDA_MAX=11`, so `nlmsg_parse()` ignores it | **Ignored** |
| `NDA_NH_ID`, `NDA_FDB_EXT_ATTRS`, `NDA_EXT_FLAGS` | Not used by these operations; would be above 4.14 `NDA_MAX` | **Not applicable** |
| `NTF_EXT_LEARNED` | Present; bridge external-learn entry; VXLAN ageing skip | **Compatible** |
| Sticky MAC (`NTF_STICKY`) | Not sent in this experiment; target lacks enforcement | **Not exercised; still excluded** |
| VRF / L3VNI / SVD / neighbor suppression | Not used by this architecture; target limitations unchanged | **Not exercised** |

The operation-level contract is source-compatible. This is **I** evidence, not a 4.14 runtime pass.
The exact 3.0.1 `bridge` binary and the FRR MIPS binary were not run on the target.

### 5.2 Route acceptance, VNI import, FDB installation and forwarding are separate

| State | How it was checked | Counterexample observed |
|---|---|---|
| Global EVPN RIB acceptance | `show bgp l2vpn evpn route type 3` | RT 65000:999 remained in the global RIB but was not imported into VNI 100 |
| VNI import / remote-VTEP state | `show evpn vni 100`, flood/MAC FDB | incompatible RT left no vtep-c flood destination or MAC |
| FDB installation | `bridge fdb show br br100` | blackholed VTEP next hop left the route and FDB installed |
| Packet forwarding | ping/TCP/UDP and outer/inner captures | blackholed VTEP next hop broke delivery despite the installed FDB |

No stage is inferred from a later stage. In particular, an established BGP session is not EVPN
functionality, a route in the global RIB is not VNI import, and an installed FDB entry is not proof of
forwarding.

## 6. Traffic and capture results

All tests ran in the N6 namespace fabric with the pinned FRR image. Results are in
[`evidence/evpn-reference/results.tsv`](evidence/evpn-reference/results.tsv).

| Test | Result |
|---|---|
| IPv6-only underlay / loopback-only IPv4 | PASS |
| IPv6 ND and known unicast, six ordered endpoint pairs | PASS |
| Bidirectional TCP, 200000-byte payload with ACK | PASS |
| IPv6 UDP, 20 datagrams | PASS |
| All-nodes IPv6 multicast (`ff02::1`) | PASS, 4 replies |
| Broadcast raw frame | PASS, outer copies=2, both remote endpoints received 1 |
| Unknown-unicast raw frame | PASS, outer copies=2, both remote endpoints received 1 |
| Outer IPv6 VXLAN capture | PASS: `2001:db8:1::a -> 2001:db8:3::c`, UDP 4789, VNI 100, inner MAC |
| Inner Ethernet/IPv6 capture | PASS: access-port ND/echo traffic |
| VNI 100/200 isolation | PASS: disjoint FDBs; a VNI 100 frame was not delivered on VNI 200 |

The outer/inner text captures are under
[`evidence/evpn-reference/captures/`](evidence/evpn-reference/captures/). Binary pcaps stayed in the
temporary working directory and were not committed.

Known-unicast delivery is distinguished from flooding by the FDB: the remote MAC is present with a
specific IPv6 destination before the unicast test. Broadcast and unknown-unicast tests use the
all-zero flood entry and produce one outer copy per remote VTEP (two remote VTEPs).

## 7. Convergence and restart observations

All timings and packet-loss figures below are wall-clock observations in private namespaces on a
20-core x86_64 host. They are not ER-X CPU, forwarding or convergence measurements.

| Event | Observation |
|---|---|
| VTEP C arrival | Its IPv6 BGP session established; vtep-a/vtep-b imported type 3 and added `2001:db8:3::c` to the HER flood lists; all six endpoint pairs then forwarded |
| VTEP C withdrawal (stop bgpd) | Type 3 route and flood destination removed from vtep-a in **0.3 s**; the remote MAC from vtep-c was also removed |
| VTEP C recovery | bgpd restarted, session re-established, state re-advertised |
| MAC mobility | vtep-b learned MAC_C locally on `m-ep`; FRR's EVPN MAC table showed `Intf: m-ep`, `Local Seq: 3`, `Remote Seq: 2`; vtep-c's route carried `MM:2`. The committed sequence shows the FDB replacement completed after vtep-c's access link was disabled and its route withdrawn: vtep-a's FDB moved to `2001:db8:2::b`, the surviving vtep-b route carried `MM:3`, and tenant traffic followed. The evidence does not establish a separate pre-withdrawal best-path transition |
| bgpd restart (vtep-b) | Session recovered and the remote MAC was re-installed; the background ping lost **55%** over a **7.4 s** window (namespace timing, not hardware) |
| Graceful restart | No `graceful-restart` capability was observed with the default configuration; the test therefore exercised withdrawal/re-advertisement, not GR retention |
| Zebra restart | Not exercised; only bgpd was restarted |

The observed sequence is consistent with FRR's MAC-mobility handling: the local learning and the
remote route's sequence state are recorded, and the FDB replacement completed after the old route was
withdrawn. The committed evidence supports the final replacement and delivery, not a claim about an
intermediate best-path state before withdrawal.

## 8. Negative controls

| Control | Observed behavior |
|---|---|
| Incompatible route target | vtep-c advertised type 2/3 with RT 65000:999. vtep-a retained the route in the **global** EVPN RIB but did **not** import it into VNI 100: no vtep-c flood destination and no vtep-c MAC state. This distinguishes RIB presence from VNI import |
| Missing EVPN address-family activation | The IPv6 session did not carry EVPN; vtep-a saw no vtep-c type 3. In this configuration the session went down (`session_up=0`), so “session up” is not a valid EVPN proof |
| Unreachable VTEP next hop | A blackhole route to `2001:db8:3::c` on vtep-a/vtep-b left the type 3 route and flood FDB entry installed, but delivery failed; removing the blackhole restored delivery. Route acceptance/FDB programming and actual reachability are separate |
| Withdrawn type 3 | Removing vtep-c's bgpd removed the route and flood destination; no stale duplicate |
| Withdrawn type 2 | The remote MAC from vtep-c disappeared with the session |
| Disabled/failed BGP session | Covered by the withdrawal and restart tests |
| VNI mismatch / unrelated VNI | VNI 100 and VNI 200 FDBs are disjoint; a VNI 100 frame sent to a VNI 200 MAC was flooded only inside VNI 100 and was absent on the VNI 200 endpoint |
| Missing/unexpected remote FDB | No manual remote FDB entries exist on the FRR VTEPs; all remote unicast and flood state in the reference fabric came from EVPN |

## 9. Independent interoperability control

The control is [`test/research/evpn-interop.sh`](../../test/research/evpn-interop.sh), with
configurations in `test/research/evpn-configs/interop-*`. It uses:

* an FRR route reflector and one FRR VTEP (A);
* **GoBGP 3.37.0** in VTEP D's namespace, originating type 2 and type 3 routes for VTEP D with IPv6
  next hop `2001:db8:4::d`, RD `10.0.0.4:100`, RT `65000:100`, VXLAN encap and an ingress-replication
  PMSI;
* a plain Linux bridge/VXLAN dataplane on VTEP D with manually programmed FDB entries for VTEP A
  (an explicitly identified comparison control, not the EVPN experiment).

The reference fabric is a full FRR-controlled VTEP implementation: FRR originates/imports the EVPN
routes and Zebra programs the FDB. The interop VTEP D is not: GoBGP originates its EVPN routes, while
D's dataplane FDB is manually programmed. The interop result must not be read as "GoBGP is a full VTEP"
or as an all-independent-code fabric.

GoBGP's type 2 was **MAC/IP** (MAC `02:00:00:00:00:0d`, IPv6 `2001:db8:100::d`); the FRR VTEPs' own
type 2 routes were MAC-only. FRR imported the MAC/IP route, but this does not demonstrate FRR's own
MAC/IP origination or ARP/ND synchronization.

Results (`19 PASS, 0 FAIL, 1 INFO`; evidence
[`evidence/evpn-interop/`](evidence/evpn-interop/)):

* GoBGP established an IPv6 EVPN session with the FRR RR; FRR A imported GoBGP type 3 and MAC/IP type 2;
* FRR A dynamically programmed the flood destination and remote MAC toward VTEP D;
* IPv6 ND and known unicast worked A→D and D→A; TCP both directions and UDP worked;
* outer IPv6 VXLAN and inner Ethernet were captured;
* the decoded BGP UPDATEs showed GoBGP's type 2/3, IPv6 next hop, RT and VNI;
* GoBGP's RIB also contained FRR A's type 2/3 routes (bidirectional control-plane exchange);
* withdrawing the GoBGP routes removed VTEP D's flood/MAC state from FRR A and broke delivery; re-adding
  them recovered.

**Limitation:** this is not a full independent VTEP implementation. GoBGP is the independent BGP EVPN
speaker; VTEP D's dataplane is ordinary Linux with manual FDB entries. No independent implementation
was available for a complete VTEP (control plane plus dataplane) on the target. The single `INFO` entry
is the independence-statement record, not a pass.

## 10. Native MIPS feasibility spike

The spike is [`test/research/evpn-mips-spike.sh`](../../test/research/evpn-mips-spike.sh), run in the
existing `lochnair/debian-crossenv:mipsel` image (Debian 9.13, GCC 6.3.0, glibc 2.24, cross kernel
headers 4.9.25). It cross-built:

| Component | Result | Unstripped size |
|---|---|---|
| pcre2 10.42 | ELF32 LSB MIPS32 rel2 shared library | `libpcre2-8.so.0.11.2` 399,008 bytes |
| json-c 0.12.1 | ELF32 LSB MIPS32 rel2 shared library | `libjson-c.so.2.0.2` 122,908 bytes |
| libyang 3.13.6 (`ENABLE_LYD_PRIV=ON`) | ELF32 LSB MIPS32 rel2 shared library | `libyang.so.3.9.14` 1,671,108 bytes |
| FRR 10.7.1 configure | Success for `mipsel-linux-gnu`, out-of-tree, bgpd+zebra, no vtysh/capabilities/protobuf | n/a |
| FRR 10.7.1 compile | **Stopped at an upstream build dependency** | no daemon binary |

| Stage | Outcome |
|---|---|
| Dependency cross-build | Success (pcre2, json-c, libyang) |
| FRR configure | Success (out-of-tree, mipsel) |
| FRR compile | Blocked at `lib/vty.lo` |
| FRR link/install | Not reached |
| ELF load under qemu | Not reached |
| Daemon startup / target kernel / EdgeOS | Not reached |

No CPU, ABI or glibc failure was observed before this build-system blocker; that does not prove the
rest of the build is free of such issues. FRR 10.7.1's `lib/vty.c` references
`VTYSH_READ`, `VTYSH_WRITE` and `VTYSH_SERV` outside the `#ifdef VTYSH` block, and `vtysh_flush` is
declared but not defined, when configured with `--disable-vtysh`. The exact compiler error is in
[`evidence/evpn-mips/blocker.txt`](evidence/evpn-mips/blocker.txt). Enabling vtysh would require
cross-building readline (and usually ncurses/termcap) for mipsel, or fixing the upstream
`--disable-vtysh` build path. That is the concrete next engineering step, not an entire embedded
distribution.

The spike did **not** reach a FRR daemon ELF, qemu loading, daemon startup, netlink interaction or
EdgeOS compatibility. No instruction-set, endianness, ABI or glibc symbol-version failure was observed
before the vtysh blocker. The cross kernel headers are 4.9.25, not the target 4.14.54 headers; that is a
userspace build limitation, not a qualification.

### 10.1 Resume details

The next agent can resume from
[`test/research/evpn-mips-spike.sh`](../../test/research/evpn-mips-spike.sh) and
[`evidence/evpn-mips/`](evidence/evpn-mips/). The successful stages were:

1. **Target/toolchain.** Debian 9.13 amd64 container with `mipsel-linux-gnu-gcc` 6.3.0, sysroot `/`,
   glibc 2.24-10 in `/usr/mipsel-linux-gnu/lib`, cross kernel headers 4.9.25, CMake 3.31.6 prebuilt,
   Python 3.5, autoconf 2.69, automake 1.15 and libtool 2.4.6. Cross-built objects are `ELF32`,
   two's-complement little-endian, `MIPS R3000`, MIPS32 rel2.
2. **Dependencies.** pcre2 10.42
   (`sha256 c33b418e3b936ee3153de2c61cc638e7e4fe3156022a5c77d0711bcbb9d64f1f`), json-c 0.12.1
   (`sha256 989e09b99ded277a0a651cd18b81fcb76885fea08769d7a21b6da39fb8a34816`; configure with
   `ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes` to avoid cross-detected
   `rpl_malloc`/`rpl_realloc`), libyang 3.13.6
   (`sha256 5cd5018f39c830f97d70616c003990287ce5e820ae2792763a49e2a1f63af8d6`,
   `ENABLE_LYD_PRIV=ON`), all installed under `/usr/mipsel-linux-gnu`. The prebuilt CMake is
   `sha256 5a1133ff103c71eb5120e2cc3de922733e7d8a26a98ae716397e8676adb367bf`.
3. **FRR.** Tag `frr-10.7.1`, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`; `./bootstrap.sh`
   in the source tree; configure and make **must be out-of-tree**.
4. **Configure invocation.** The exact successful run is line 1 of
   [`evidence/evpn-mips/logs/frr-configure.log`](evidence/evpn-mips/logs/frr-configure.log). It is
   equivalent to:

   ```bash
   cd "$FRR_BUILD_DIR" && \
     PKG_CONFIG_LIBDIR=/usr/mipsel-linux-gnu/lib/pkgconfig \
     LDFLAGS=-L/usr/mipsel-linux-gnu/lib CPPFLAGS=-I/usr/mipsel-linux-gnu/include \
     "$FRR_SRC/configure" --host=mipsel-linux-gnu --build=x86_64-linux-gnu \
       --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
       --sbindir=/usr/lib/frr --libdir=/usr/lib/mipsel-linux-gnu \
       --disable-vtysh --disable-capabilities --disable-doc --disable-watchfrr \
       --disable-mgmtd --disable-ospfapi --disable-ospfd --disable-ospf6d \
       --disable-ripd --disable-ripngd --disable-isisd --disable-pimd \
       --disable-pbrd --disable-nhrpd --disable-ldpd --disable-eigrpd \
       --disable-babeld --disable-vrrpd --disable-bfdd --disable-pathd \
       --disable-fabricd --disable-protobuf --with-crypto=internal
   ```

5. **Compile failure.** `make -j"$(nproc)"` stops at `lib/vty.lo` with:

   ```
   lib/vty.c:154:13: error: 'VTYSH_READ' undeclared (first use in this function)
   lib/vty.c:2933:7: error: 'VTYSH_READ' undeclared (first use in this function)
   lib/vty.c:2934:7: error: 'VTYSH_WRITE' undeclared (first use in this function)
   lib/vty.c:2974:7: error: 'VTYSH_SERV' undeclared (first use in this function)
   lib/vty.c:101:12: warning: 'vtysh_flush' used but never defined
   make[1]: *** [lib/vty.lo] Error 1
   ```

   Root cause: `lib/vty.c` defines `VTYSH_SERV/READ/WRITE` inside `#ifdef VTYSH` (lines 68-71) but
   uses them outside the guard; `vtysh_flush` is declared but not defined when vtysh is disabled.
   Resolve by enabling vtysh and cross-building readline/ncurses for mipsel, or by a minimal upstream
   build fix. This is a build-system blocker, not evidence of a CPU/ABI/glibc incompatibility.
6. **ABI evidence.** The dependency libraries are `ELF32` LSB MIPS32 rel2; sizes and `NEEDED` entries
   are in [`evidence/evpn-mips/elf/cross-dependencies.txt`](evidence/evpn-mips/elf/cross-dependencies.txt).
   The compiler's `-print-sysroot` is `/`; `libc.so.6` resolves to
   `/usr/mipsel-linux-gnu/lib/libc.so.6` with glibc 2.24-10.
7. **Not reached.** FRR link/install, stripped daemon sizes, `readelf --version-info` GLIBC symbol
   audit, qemu ELF/startup, daemon netlink interaction and EdgeOS compatibility. Those are the
   next-milestone gates, not passes.

## 11. External dataplane interface assessment

The question is whether an existing FRR interface can support an external EVPN dataplane with the
required bidirectional semantics: outbound forwarding-state export (flood lists, remote MACs, VNIs,
interface state) **and** reverse synchronization of local MAC discovery and remote FDB intents so that
local type 2/3 routes can be originated.

| Interface | Outbound forwarding state | Reverse/local-MAC semantics | Assessment |
|---|---|---|---|
| `dplane_fpm_nl` | Yes: dplane contexts are netlink-encoded, including `DPLANE_OP_MAC_INSTALL/DELETE`, VXLAN flood/VTEP operations and remote-MAC walks (`zebra/dplane_fpm_nl.c`) | No: `fpm_read()` only accepts `RTM_NEWROUTE` as `DPLANE_OP_ROUTE_NOTIFY`; other inbound message types are logged/ignored. No `RTM_NEWNEIGH`/local-MAC channel | Insufficient for L2 EVPN |
| FPM protobuf | Route messages only (`fpm/fpm.proto`: `AddRoute`, `DeleteRoute`, nexthops; no FDB/MAC/VNI) | No | Insufficient |
| Zebra dplane provider API | In-process C plugin (`dplane_provider_register()` in `zebra/zebra_dplane.h`) | In-process only, not a remote interface | Not an external boundary |
| ZAPI | Yes: `ZEBRA_VNI_ADD`, `ZEBRA_MACIP_ADD/DEL` (local MAC to bgpd), `ZEBRA_REMOTE_MACIP_ADD/DEL` (remote MAC to zebra), VNI/VTEP messages (`lib/zclient.h`) | Potentially yes, but only by implementing a ZAPI client that also owns local MAC learning, FDB add/replace/delete, reconnect/replay and partial-programming recovery | This is option **D**, a custom local agent; not implemented or authorized here |

The FPM netlink stream is a one-way export with an inbound route-notification path; it is not a
bidirectional EVPN dataplane protocol. ZAPI is an internal daemon protocol, not a stable external
contract. Within the investigated FRR 10.7.1 interfaces and versions, no existing supported interface
provides the required local-MAC-to-control-plane and control-plane-to-FDB round trip without a custom
agent. This is not a claim that every possible external dataplane architecture is impossible: a future
FRR API, a different FRR version, a different implementation, or a purpose-built agent could be
engineered. Those remain separate options; only option C as "use one of these existing interfaces
without a custom agent" is not viable.

## 12. Engineering disposition

| Option | Evidence-based assessment |
|---|---|
| **A. Native FRR bgpd+zebra on EdgeOS** | Smallest protocol surface: FRR's own EVPN/Zebra path, no custom agent. The x86 lab fabric works. The MIPS build is not complete: the upstream `--disable-vtysh` build dependency is the concrete blocker; enabling vtysh needs readline/ncurses. Memory/flash and EdgeOS coexistence remain unmeasured |
| **B. Native FRR with isolated routing-state ownership** | Same protocol surface as A, but requires an explicit ownership boundary and lifecycle/packaging design. The target has no VRF in the shipped configuration, so isolation cannot rely on a VRF. Attractive only after A's build and ownership model are resolved |
| **C. External FRR using an existing supported dataplane interface** | Not viable with the investigated FRR 10.7.1 interfaces: FPM exports L2 state but does not accept local MAC/FDB intents; dplane is in-process; ZAPI is internal. This is scoped to those interfaces/versions, not a claim that all external architectures are impossible |
| **D. External FRR plus a custom local agent** | Technically possible via ZAPI, but the agent would own local MAC learning, FDB synchronization, type 2/3 withdrawal/replay, reconnect/restart, partial `master self` failure recovery, interface delete/recreate and dual-writer protection. It is a substantial new dataplane implementation, not glue; not selected or implemented |
| **E. Another existing BGP EVPN implementation** | GoBGP 3.37.0 interoperates as an independent control plane in the lab, but it is not a full VTEP and has no measured MIPS build, RSS or flash data. It does not remove the dataplane/ownership work and is not demonstrably smaller |

**Recommendation.** Keep **A/B (native or isolated FRR)** as the leading architecture, but do not claim
native feasibility yet. The next bounded step is to resolve the MIPS vtysh build dependency (cross-build
readline/ncurses, or fix the upstream `--disable-vtysh` build path), produce stripped `zebra`/`bgpd`,
and run qemu ELF/startup checks. Only then should a separately authorized hardware session measure
RSS/flash, module interaction and coexistence with the EdgeOS Quagga-family stack. Do not start D as
the default; option C is not viable with the investigated existing interfaces.

## 13. Reference resource measurements

These are x86_64 process measurements from the running reference fabric. They are **not** an ER-X
estimate and must not be extrapolated to MIPS.

| Process | RSS (KiB) | PSS (KiB) |
|---|---|---|
| rr-zebra | 11,088 | 6,322 |
| rr-bgpd | 15,792 | 10,318 |
| vtep-a-zebra | 11,504 | 6,591 |
| vtep-a-bgpd | 15,808 | 10,117 |
| vtep-b-zebra | 11,484 | 6,499 |
| vtep-b-bgpd | 15,556 | 9,989 |
| vtep-c-zebra | 11,528 | 6,494 |
| vtep-c-bgpd | 15,620 | 10,021 |

Binary sizes in the x86_64 image: `zebra` 8,029,072 bytes; `bgpd` 15,015,952 bytes; `vtysh`
19,574,088 bytes; `libfrr.so.0.0.0` 7,508 KiB; `libyang.so.3.9.14` 1,432 KiB. The MIPS dependency
sizes are in section 10; no MIPS daemon binary exists.

## 14. Limitations and open items

* No physical ER-X, no target-kernel runtime, no hardware forwarding, no hardware RSS.
* The 4.14 compatibility matrix is source-level (**I**), not a target runtime pass. The exact 3.0.1
  `bridge` binary and the FRR MIPS binary were not executed on the target.
* No MIPS FRR daemon binary: the spike stopped at the upstream `--disable-vtysh` build dependency.
  The 4.9.25 cross kernel headers are not the 4.14.54 target headers.
* The GoBGP control plane is independent, but VTEP D is ordinary Linux with manual FDB; no full
  independent VTEP implementation was available.
* No EVPN multihoming, VRF/L3VNI, type 5, anycast gateway, neighbor suppression, sticky enforcement,
  SVD or hardware offload.
* Namespace convergence times and packet loss are not ER-X performance.
* EdgeOS coexistence and FDB ownership remain an unresolved engineering requirement.

## 15. Reproduction

```bash
# 1. Pinned lab image
test/research/frr-lab/build.sh

# 2. Reference fabric (inside the pinned image)
docker run --rm --privileged -v "$PWD:$PWD" -w "$PWD" \
  -e EVPN_EVIDENCE_DIR="$PWD/docs/research/evidence/evpn-reference" \
  -e EVPN_FRR_IMAGE_ID=evpn-frr-lab:10.7.1@sha256:37a151e3cb4583125ca02d9b854b4ac03659603877ce606989df8f8b6092ed0e \
  evpn-frr-lab:10.7.1 bash test/research/evpn-reference.sh

# 3. GoBGP interoperability control (GoBGP binaries mounted at /opt/gobgp)
docker run --rm --privileged -v "$PWD:$PWD" -w "$PWD" \
  -v "$GOBGP_BIN:/opt/gobgp:ro" \
  -e EVPN_EVIDENCE_DIR="$PWD/docs/research/evidence/evpn-interop" \
  evpn-frr-lab:10.7.1 bash test/research/evpn-interop.sh

# 4. MIPS cross-build spike
docker run --rm -v "$PWD:$PWD" -w "$PWD" \
  -v "$MIPS_SRC:/mips-src:ro" -v "$FRR_SRC:/frr-src:ro" \
  -e EVPN_MIPS_EVIDENCE_DIR="$PWD/docs/research/evidence/evpn-mips" \
  lochnair/debian-crossenv:mipsel bash test/research/evpn-mips-spike.sh
```

The reference fabric result is **38 PASS, 0 FAIL, 2 INFO**; the interop control is **19 PASS, 0 FAIL,
1 INFO**; the MIPS spike is **7 PASS, 1 FAIL** (the concrete build blocker). `INFO` entries are
observations, not passes: the reference fabric's two are the absence of a graceful-restart capability
and x86_64 resource data; the interop entry is the independence statement. The MIPS 7 PASS are
dependency/configure steps; no FRR daemon binary was produced. The FRR evidence directory
contains `results.tsv`, `summary.txt`, `run.env`, `topology.txt`, BGP/FDB/netlink text and capture
texts. No binary pcaps are committed.

Repository state at the time of the run: base `main` `0732df8`, branch
`research/ipv6-evpn-reference`; `crane.txt` preserved untracked; no push, merge, tag or release.

## 16. Deliverable index

| # | Deliverable | Where |
|---|---|---|
| 1 | Exact FRR revision and environment | section 2, `test/research/frr-lab/`, `evidence/evpn-reference/run.env` |
| 2 | Reproducible IPv6-only topology | section 3, `test/research/evpn-reference.sh` |
| 3 | Complete FRR configurations | `test/research/evpn-configs/`, `evidence/evpn-reference/frr-configs/` |
| 4 | Type 2/3 BGP UPDATE evidence | section 4.4, `evidence/evpn-reference/bgp/bgp-updates.txt` |
| 5 | Netlink and FDB programming evidence | section 5, `evidence/evpn-reference/netlink/`, `fdb/` |
| 6 | Application delivery | section 6, `evidence/evpn-reference/captures/` |
| 7 | VTEP arrival/withdrawal | section 7, `results.tsv` T05/T06/T29-T31 |
| 8 | MAC mobility | section 7, `results.tsv` T32-T35 |
| 9 | Control-plane restart/recovery | section 7, `results.tsv` T36-T37 |
| 10 | Negative controls | section 8, `results.tsv` T23-T30 |
| 11 | Target-kernel compatibility matrix | section 5.1 |
| 12 | Independent interoperability | section 9, `evidence/evpn-interop/` |
| 13 | Native MIPS build feasibility/footprint | section 10, `evidence/evpn-mips/` |
| 14 | Reference process resources | section 13, `evidence/evpn-reference/resources.txt` |
| 15 | External-controller assessment | section 11 |
| 16 | Recommended next step | section 12 |
| 17 | Base/branch/HEAD/status | section 15 |

## 17. References

* [`evpn-kernel-capabilities.md`](evpn-kernel-capabilities.md) — Phase I target-source analysis and
  the original capability matrix.
* [`evpn-roadmap.md`](evpn-roadmap.md) — phase boundaries and open decisions.
* [`vxlan-pmtud.md`](vxlan-pmtud.md) — underlay/overlay MTU basis.
* FRR 10.7.1 source, tag `frr-10.7.1`: `bgpd/bgp_evpn.c`, `bgpd/bgp_zebra.c`,
  `zebra/zebra_vxlan.c`, `zebra/rt_netlink.c`, `zebra/dplane_fpm_nl.c`, `lib/zclient.h`,
  `zebra/zebra_dplane.h`, `fpm/fpm.proto`.
* GoBGP 3.37.0, EVPN CLI documentation (`macadv`, `multicast`, `pmsi`, `encap vxlan`).
* Linux 4.14.54 `drivers/net/vxlan.c`, `net/core/rtnetlink.c`, `net/bridge/br_fdb.c`,
  `include/uapi/linux/neighbour.h` (target source lineage in the Phase I record).
