# MT7621 forwarding and native IPv6 EVPN: Phase VII final review

**Status:** final review, 2026-11-30 UTC. Reviewed HEAD `ad287d9`; the
final-review commit is on top. Branch `research/mt7621-forwarding-performance`,
base `main` `179df585167baddafaa2bfaae075fc6012b9fbad`.
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), EdgeOS 3.0.1, Linux
`4.14.54-UBNT`, MT7621.
**Scope:** evidence review, documentation correction, consolidated tables,
local validation, branch publication and PR creation. **No physical router
access, no HNAT change, no networking tuning, no kernel/driver change, no
upstream FRR work and no product integration.**

The original Phase VII-A and B1-B5 measurements are preserved. This record
corrects the final summary; it does not re-run the physical experiments.

## 1. Coverage and status

Statuses are for the question, not for the whole phase: **completed** = the
measurement/analysis exists within its stated limits; **partial** = some
sub-question remains open; **blocked** = an external constraint prevents the
test; **unexecuted** = not run.

| Area | Evidence | Status | Finding | Limit |
|---|---|---|---|---|
| HNAT forwarding path | VII-A, B1 | partial | Hardware flow established after the 30-packet binding; route/firewall controls distinguish pre-bind and bound behavior | FOE/PPE not exposed; global HNAT on/off unexecuted |
| `itf0` ownership/drops | B0, B1, B2 | completed source; partial loss localization | `itf0` is the `mtk_soc_eth` GMAC; `rx_dropped` only on `page_frag_alloc()` failure (`mtk_eth_soc.c:1045`); CPU-path page pool | The small-packet loss is not localized to one physical layer |
| Generator/receiver calibration | B2, B4 | partial | Generator 58,244 pps; host receiver ~32 kpps at 40k offered; non-linear above | No paced generator/second host; virtio/hypervisor unobservable |
| Software bridge | B3 | partial | veth bridge TCP 614.6/613.0 Mbps, UDP 1400 50/50, UDP 64 3.84/3.84; P03 physical ingress blocked by the `mv7` macvlan bridge port | Vendor 4.14 macvlan limitation; no physical-ingress bridge |
| Matched IPv4/IPv6 | VII-A, B0, B2, B3, B4 | partial | Static VXLAN 183 Mbps IPv6/214 Mbps IPv4; direct endpoint 558/510.6; native software/HNAT and veth bridge measured | Paths/endpoints differ; no isolated incremental cost |
| Namespace traversal overhead | B3, B4 | unexecuted | No matched namespace-without-VXLAN pair | Would need a new matched topology |
| Per-logical-CPU/interrupt | B3, B4 | completed observation | Software path CPU0/CPU3-heavy; veth bridge spread 49/54/48/60%; HNAT 8-17%; EVPN per-CPU spread; Ethernet IRQ/RPS reported | No IRQ/RPS/XPS change; aggregate can hide one logical CPU |
| EVPN runtime | B4 | completed functional | Three peers, VNI 5001, dynamic FDB, tenant 0%; identity reconciled below | Two forwarding VTEPs, one control-plane route source |
| Static vs EVPN | B4 | partial | Single-flow TCP 233-248 vs 209/188/198 Mbps; no static multi-flow | Single runs; no statistical equivalence or intrinsic-benefit claim |
| UDP/small packet | B4 | partial | Payload sizes, offered/received pps and softnet/time_squeeze retained; no clean PPS ceiling | Sender pacing and target softnet both present; host virtio |
| Replication | B4 | partial | Retained pcaps 20/21 outer request frames; under-load A path 0/35,711 lost | Earlier 40/42 derived count not reproducible; B +1 unresolved |
| Route generation | B4 | completed API; partial wire | 10/100/1,000 API prep+submit 8/75/702 ms; 10-route wire 10 UPDATEs/6.75 ms; 100/1,000 wire counts missing | No intrinsic ER-X convergence claim |
| Profiling/optimization | B5 | completed inventory/ranking | No function-level profiler; optimization ranking below | Function-level profiling unexecuted |
| Global HNAT comparison | B5 | unexecuted | Procedure prepared | Requires maintainer authorization |
| Cleanup | B5 | completed target; host residue | Production restored to H0; B4 resources removed | Host pre-existing/residual resources documented |

## 2. B0-B3 results included in the consolidation

* **VII-A:** HNAT transit 411-503 Mbps TCP and ~355 Mbps at 1400 B UDP
  (0-11% loss) at 4-14% ER-X CPU; 44-80% loss at 64-512 B UDP at the offered
  rates. Static VXLAN 183 Mbps TCP over an IPv6 underlay and 214 Mbps over an
  IPv4 underlay; direct endpoint baselines 558/510.6 Mbps. ICMP software
  path 1.4-7.1 kpps at 10-51% CPU (host-generator-limited). P03 physical
  bridge failed (100% loss).
* **B0:** the original `BASELINE-4-*` rows were IPv6; the corrected direct
  IPv4 endpoint is 510.6/506.8 Mbps TCP and 50.0/49.8 Mbps UDP at 1402 B. The
  ~224,646 `itf0` rise was the ER-X userspace endpoint diagnostic before the
  HNAT matrix, not the matrix; all 37 transit rows had zero
  `itf0`/`eth1`/`switch0.65` drop deltas. Fresh H0 baseline matched.
* **B1:** the HNAT boundary, `itf0` source ownership and negative controls.
  A 10 Mbps 1400 B flow had `mv7` +118/+97, `switch0.65` +4,267/+4,268,
  `itf0` +43,012/+42,877 and `eth1` +25,637/+35,038 for 17,857 packets; the
  namespace/software path saw only the pre-bind fraction. Before-flow route/
  firewall controls were 100% loss; mid-flow controls were 0% loss with rule
  counter 0, establishing the policy caveat. The small-packet ramp
  (64/128/256/512/1400 B) localized the loss to the host/virtio receive side,
  with ER-X drops/overflow/qdisc zero; the historical `itf0` attribution is
  withdrawn.
* **B2:** a `sendmmsg` IP-option generator (HNAT-ineligible) vs the no-option
  HNAT control; the matched 1,000 pps probe traversed `mv7` (+3,009) vs +43.
  The 64 B software path plateaued ~27k pps on this path, with `itf0`
  `page_frag_alloc` drops and softnet/time_squeeze; 1400 B handled 20k pps
  clean; HNAT handled 58,244 pps with zero `itf0` drops. The generator max
  was 58,244 pps; the host receiver ~32 kpps at 40k offered, non-linear at
  58k. The 27k figure is a **path-specific plateau**, not a clean
  device-independent PPS ceiling.
* **B3:** P03 is a `mv7` macvlan bridge-port limitation, not VLAN/FDB/
  membership; the veth bridge is the valid software-bridge baseline
  (TCP 614.6/613.0, UDP 1400 50/50, UDP 64 3.84/3.84 Mbps, 0% loss; ER-X CPU
  53.0% aggregate, CPU0/1/2/3 49.4/54.3/47.9/60.2; NET_RX +162,852; softnet 0,
  time_squeeze 1,424). The VXLAN and veth paths are not exchangeable.

## 3. EVPN runtime identity reconciliation

The Phase VI record's **86 files** are **69 regular files + 17 symlinks**;
there are 16 directories and 102 tar entries. The 69-line SHA-256 manifest
covers the regular files; the symlinks were part of the same extracted
archive but are not separately hashed. The B4 "69-file payload" is therefore
a regular-file manifest subset, **not a reduced deployment**.

| Item | Identity |
|---|---|
| FRR source | 10.7.1, `f8c0b08` + patches `d9f798d7f`, `cf43a6285` |
| Build/install artifacts (unstripped) | zebra `2648f6cc…`, bgpd `27d87a56…`, mgmtd `eb1772f6…`, staticd `2bdd4a27…`, vtysh `afde8580…`, libfrr `c86f4fdf…`, libmgmt `06f5a2a7…` |
| Deployed archive | `minimal-mgmt-stabilized-stripped.tar.gz`, 6,368,017 B, SHA-256 `128fb825…`; 102 tar entries (69 regular, 17 symlinks, 16 dirs) |
| Deployed stripped binaries | zebra 2,194,804 `67bc536e…`; bgpd 4,159,780 `ee57cd50…`; mgmtd 396,764 `8a0b61cd…`; staticd 266,564 `d572a0d4…` |
| Deployed stripped clients/libs | vtysh 5,304,740 `bd8e16bd…`; libfrr 2,317,688 `2a7a98d6…`; libmgmt 231,792 `a5670f16…` |
| Staging | `/root.dev/vxres-20261130/root`; 69 regular files SHA-verified |
| Daemons | mgmtd, zebra, staticd, bgpd; `vtysh` is a client |

The Phase VI **33,680 KiB max aggregate RSS** is the sum of **three sampled
PIDs**' `VmRSS` (9,196 + 10,544 + 13,940); the Phase VI record describes four
daemons, so the three-PID sample's daemon identity and the fourth daemon are
not retained. The B4 **18,108 kB** is the sum of **four daemons'** `VmRSS`
(mgmtd 4,208 + zebra 4,468 + staticd 1,524 + bgpd 7,908) in a 21 s quiescent
sample; it is not PSS. The Phase VI **24,314 KiB PSS** is a separate metric.
The Phase VI and B4 figures are **not equivalent**; B4 is not evidence of a
smaller footprint. The same corrected build family and four-daemon inventory
are described, but the measurement sets/conditions differ.

The three BGP EVPN peers are A, B and GoBGP. A and B are the **two remote
forwarding VTEPs**. GoBGP is a control-plane route source represented as a
remote VTEP with `flood: -` (no dataplane) for the route-generation
experiment; it is not a third forwarding VTEP. E01-E05 and the static control
used A/B; the route-generation experiment added GoBGP.

## 4. Static versus EVPN correction

Single-flow TCP point estimates: EVPN ER-X→A 233.76/233.65, ER-X→B
247.78/247.64, A→ER-X 206.00/202.95, B→ER-X 209.36/206.13 Mbps; static
ER-X→A 209.01/208.84, ER-X→B 198.42/198.24, A→ER-X 188.18/185.56 Mbps.
Multi-flow/aggregate: E03 concurrent 161.82+154.04 = 315.86 Mbps; E05
bidirectional 144.27+146.67 = 290.94 Mbps. No static multi-flow control was
run.

These are single, non-interleaved runs. They do not establish statistical
equivalence, an intrinsic EVPN throughput benefit, or a precisely quantified
absence of dataplane overhead. The static control used manually installed
A/B tenant-MAC and all-zero flood FDB entries with FRR stopped
(`self permanent`); EVPN used zebra-programmed `extern_learn` entries with
FRR/GoBGP active. The kernel FDB state is equivalent only for those A/B
known-unicast entries, not for the complete control-plane state; the static
control had no GoBGP/type-3 route source. The appropriate conclusion is that
**no obvious steady-state FRR forwarding penalty was observed within the
tested configurations and measurement limitations**. The quiescent FRR CPU
observation (0 ticks/21 s) is reported separately and does not quantify
forwarding overhead.

## 5. UDP and small-packet definitions

The 64 B and 1400 B figures are iperf3 UDP **application-payload** sizes, not
IP packets, Ethernet frames or outer VXLAN frames. IP/Ethernet and outer
IPv6/UDP/VXLAN encapsulation make the actual frames larger. Offered/received
PPS are payload-derived from the iperf3 receiver bytes.

| Case | Offered/recv Mbps | Offered/recv pps | Loss | ER-X softnet drop/squeeze |
|---|---:|---:|---:|---:|
| UDP 1400 B, 100M | 99.98 / 77.86 | 8,927 / 6,952 | 22.13% | 33,737 / 2,640 |
| UDP 1400 B, 200M | 199.98 / 28.28 | 17,855 / 2,525 | 85.86% | 166,735 / 2,445 |
| UDP 1400 B, 400M | 399.87 / 22.73 | 35,703 / 2,030 | 94.32% | 578,477 / 4,937 |
| UDP 1400 B, 100M, `--fq-rate` | 99.99 / 88.14 | 8,927 / 7,870 | 11.85% | 18,225 / 2,839 |
| UDP 64 B, 10M | 10.00 / 6.41 | 19,529 / 572 | 35.93% | 5,419 / 2,970 |
| UDP 64 B, 20M | 20.00 / 5.34 | 39,057 / 477 | 73.27% | 257,099 / 4,551 |
| UDP 64 B, 40M | 37.71 / 4.04 | 73,655 / 361 | 89.29% | 653,008 / 5,130 |
| TCP 4-flow A→ER-X | 294.26 / 285.98 | — | — | 98 / 6,037 |

`--fq-rate` reducing the 1400 B loss from 22.1% to 11.9% shows sender pacing
contributes. The ER-X softnet drops and time_squeeze are nonzero at the same
time, so the loss cannot be attributed solely to endpoint pacing. The data do
not establish a clean software-forwarding PPS ceiling. The ER-X userspace UDP
sender is itself CPU-bound (46.9 Mbps at 1400 B, 2.86 Mbps at 64 B); the
ER-X→host rows are endpoint-limited. TCP is ACK-paced and reaches
294.26/285.98 Mbps four-flow.

## 6. Replication evidence reconciliation

The retained pcaps for 20 BUM requests contain **20 outer request frames at A
and 21 at B**; the single-VTEP (B withdrawn) capture contains 21 at A and 0 at
B. The earlier table's A=40/B=42 and A=42/B=0 were a derived `tcpdump -r`
count that is **not reproducible** from the retained pcaps; they are a
counting/capture discrepancy, not forwarding loss. The B +1 is unresolved.
The retained data do not establish a forwarding loss, a capture loss, a
counter-timing difference or a causal bridge/VXLAN duplication explanation.
The A=40/B=42 count must not be used as a per-request replication metric.

The independent under-load withdrawal remains: ER-X→A and ER-X→B UDP 20M/
1400 B for 20 s, B bgpd stopped at t=10 s; the A receiver log records
**20.0 Mbps for 20 s, 0/35,711 lost (0%, 47.7 MB)**. The B receiver falls to
0.00 bits/sec and its client control connection ends with `select failed`;
the ER-X VNI during the event shows A and the GoBGP route-source VTEP. This
preserves the forwarding-through-the-surviving-path result.

## 7. Route generation staging and route-target scope

The 8/75/702 ms figures are controller preparation + GoBGP API submission
over one persistent gRPC connection; they are **not** BGP transmission time,
physical-router reception, global RIB acceptance, VNI import, kernel FDB
completion or forwarding convergence. The 10-route wire capture is host-side
(p7a `mva7`, source `2001:db8:7a::14`) and records 10 BGP UPDATEs in 6.75 ms;
the ER-X reception is evidenced by its BGP RIB/VNI/FDB state, not a
target-side capture. The 100/1,000 wire counts are missing because the initial
`tcp port 1179` filter missed the established connection. The 1 s first poll
is an upper bound.

The synthetic FDB count is the number of `bridge fdb show dev vxe7` lines
with `dst 2001:db8:7a::14`; in the observed snapshot it was one line per
synthetic MAC and no matching all-zero flood entry was present, so it equaled
the synthetic MAC count there. It is **not** a deduplicated unique-MAC count
by construction and could include an aggregate entry if the representation
changed. VNI MACs, EVPN RIB, total FDB lines and the bridge-master count are
different objects.

The route-target experiment used the exact 8-byte two-octet-AS extended
communities `00 02 FD F2 00 00 13 89` (transitive, `RT:65010:5001`) and
`40 02 FD F2 00 00 13 89` (non-transitive, `UNK:64,2`). The ER-X accepted the
non-transitive route into its BGP RIB but did not import it into VNI 5001;
the transitive encoding imported 10 MACs and programmed 10 FDB entries. This
is scoped to FRR 10.7.1, VNI 5001, the auto import RT and this one controlled
experiment, not a general FRR route-target rule.

A single type-3 IMET route for GoBGP (`2001:db8:7a::14`) was added once; the
ER-X represented it as a remote VTEP with `flood: -`. A/B remain the two
forwarding VTEPs.

## 8. Hardware acceleration distinctions

Keep separate:

* **Hardware switching** - the MT7530 switch forwards Ethernet frames; the
  ER-X switch port/hairpin evidence is not proof of a hardware-routed flow.
* **Hardware flow forwarding** - the vendor HNAT/FOE path (`net/nat/hw_nat`;
  `PpeTxHandler`/`PpeSetEntryBind`, binding threshold 30) is a routed
  IPv4/IPv6 TCP/UDP flow offload. Its FOE state is not exposed; the path is
  inferred from source, the counter split (pre-bind namespace vs physical
  port), packet-socket visibility and the route/firewall controls.
* **Linux software forwarding** - the software path (`itf0` page pool,
  softnet, per-CPU) is the path for the research/EVPN VXLAN and the B2
  IP-option control.
* **Checksum/segmentation offload** - NIC/stack offload is separate; no
  evidence establishes it as the dominant bottleneck.
* **VXLAN tunnel offload** - none was observed; the EVPN/static VXLAN
  encap/decap is software.

Missing `mv7`/`switch0.65` counters after binding are consistent with a
hardware flow but are **not alone proof** of a forwarding-policy bypass. The
before-flow controls (100% loss for route/firewall removal) and mid-flow
controls (0% loss, rule counter 0) are the policy evidence; the FOE state
remains inferred. The exact global HNAT enabled/disabled comparison is
unexecuted. The complete proposed procedure is
[`hnat-global-comparison-procedure.md`](hnat-global-comparison-procedure.md);
no global change is authorized by this review.

## 9. Cleanup, ownership and evidence

B4-owned resources removed: ER-X `vxres7`, `/root.dev/vxres-20261130`, the
research FRR/iperf3 and `/tmp` scripts; host `p7a`/`p7b` (with the EVPN/tenant
objects), GoBGP, reference FRR, iperf3, B4 config/run/log files.

| Remaining host resource | Ownership determination | Action |
|---|---|---|
| `/tmp/b4-frr.uclCd3`, `/tmp/b4-frr.vfl6Id` library subtrees | Current B4 reference-FRR extraction; not running | Left; recursive deletion blocked by the host sandbox; documented residue |
| `vxlan903`, `vxlan900c` | Present in the B0 host inventory; predates the B4 experiment; earlier research, ownership uncertain | Left; not deleted |
| `frr-mips-lab` production/build and `zt`/native-mgmt zebra processes | Phase IV/VI lab; predates B4 | Left; not B4-owned |
| 15 `sadr-*` namespaces | Unrelated edgeos-ipv6-sadr work | Preserved |
| `crane.txt` | Untracked, unrelated | Preserved |
| Docker/tailscale/`br-a37...`/veths | Host infrastructure, unrelated | Preserved |

The B4-owned resources are not a complete host restoration; the residue above
is retained/documented rather than deleted where ownership is uncertain or
the host sandbox blocks it.

**Privacy.** The B5 production verification was sanitized: production
addresses, prefixes, BGP peers, host/WAN/tailscale/other-service addresses
and the self-matching process line are replaced by placeholders; the
config/firewall/hw_nat/memory/NAND measurements are retained. The vendor
EdgeOS login banner was stripped from the text evidence; the B4/B5 helper
scripts require `ERX_HOST` and no longer contain the management address; the
B3 p7a neighbor entry is sanitized to
`<prod-router-link-local>`/`<prod-mac>`. Two B5 route prefixes that escaped the
first sanitization pass are replaced by `<prod-lan>`/`<prod-vlan-990>`; the B5
checksums are regenerated. The B4 route capture contains only
`2001:db8:7a::1`/`::14`; the HER captures only `2001:db8:7a::1`/`::2` and
`ff02::1`; the B1 first-packet evidence uses the experimental research MACs
(`3e:d0:6c:e1:7e:b5`, `f2:69:d9:f3:44:cb`, `4e:0b:17:af:ad:87`); the B3 P03
production MACs are redacted. No production address/prefix/MAC remains in the
committed research evidence.

**Evidence.** The B4 evidence is 4.0 MB/379 files (377 before the two added
identity/replication files); the B1-B3 and B4 raw JSON, counter, monitor and
capture files are reproducibility-relevant. The `.err` banners and the
wrong-filter BGP pcaps were excluded; the summaries are derived from the raw
files. The B2/B3/B4/B5 checksums are regenerated after the
documentation/identity/README/sanitization corrections; the original
measurement files are unchanged. No generated cache trees are committed.

## 10. Ranked Phase VIII proposals

| Rank | Proposal | Evidence | Expected benefit | Work | Reversibility | Production impact | Measurement |
|---:|---|---|---|---|---|---|---|
| 1 | `itf0` RX page pool/NAPI/softnet backlog | B2 64 B path-specific plateau ~27k pps with `page_frag_alloc` drops; B4 softnet/time_squeeze | High for software path | Driver/NAPI/page-pool | High | High | 64 B paced ramp; `itf0`/softnet/time_squeeze |
| 2 | RPS/IRQ affinity and per-CPU distribution | B4 CPU0/2/3 40-80%, softnet; Ethernet IRQ CPU0, RPS 0xe | High for software path | Sysctl/IRQ affinity | High | High | Per-CPU, interrupts, softirq/softnet |
| 3 | VXLAN GSO/GRO/offload/queueing | B4 TCP 232-294 Mbps; UDP bursts/softnet; no hardware VXLAN offload | Medium | Kernel/driver/queue | Low | High | EVPN TCP/UDP; `tc`/`ethtool`/capture |
| 4 | Generator/receiver methodology | ER-X userspace endpoint, virtio VM, shared 1 GbE, ~32 kpps receiver, UDP pacing | High for measurement validity | Paced generator/second host | High | Low | Generator/receiver capacity/pacing |
| 5 | Global HNAT comparison | B1/B2/B4 acceleration boundary | High for policy | Maintenance window | High | High | The separate procedure |
| 6 | Function-level profiling tooling | No perf/oprofile/gdb/strace; tc/ethtool/tcpdump present | High for visibility | Tooling/kernel config | Medium | Low | Function-level profile |

No claim is made that GSO, checksum offload, memory bandwidth or skb copying
is the dominant bottleneck. The first implementation target is the software
receive path (`itf0` page pool/NAPI/softnet), then CPU/IRQ distribution, then
VXLAN encap/decap/queueing.

## 11. Global HNAT comparison: exact proposed commands

The current configuration is `set system offload hwnat enable` and
`set system offload ipsec enable`; `show ubnt offload` reports IPSec and
HWNAT loaded; `/proc/mt7621/hw_nat` is 1. The full procedure, effects,
verification and test matrix are in
[`hnat-global-comparison-procedure.md`](hnat-global-comparison-procedure.md).

Disable (proposed, requires authorization):

```
configure
set system offload hwnat disable
commit
save
exit
show ubnt offload
cat /proc/mt7621/hw_nat
```

Targeted rollback:

```
configure
set system offload hwnat enable
commit
save
exit
show ubnt offload
cat /proc/mt7621/hw_nat
```

No reboot or manual module reload is expected; if the setting does not apply,
stop and report. A blind full-config restore is not the rollback: restore only
the `system offload hwnat` node, preserving unrelated legitimate production
changes. Post-restore checks: HWNAT loaded/`hw_nat=1`, config SHA, normalized
firewall `8a2d926…`/`a792dff…`, 157/141 rules/35 ipsets, production BGP/
Route64, memory, management. **Not executed.**

## 12. Validation, publication and final HEAD

Reviewed HEAD `ad287d9`. This final-review commit is the PR head; the exact
HEAD and PR URL are returned with the PR. Local validation: `test/run.sh`
ALL TESTS PASSED; shellcheck and `perl -c` pass; `git diff --check` clean;
the B1-B5 evidence checksums pass after the B2/B4/B5 README/identity/
sanitization updates; the committed Go route generator builds. The branch is
published to `origin/research/mt7621-forwarding-performance`; the PR targets
`main` with the title
`research: characterize MT7621 forwarding and native IPv6 EVPN performance`.
No merge has been performed.

## 13. Outstanding limitations

* The global HNAT enabled/disabled comparison is unexecuted; the procedure
  requires maintainer authorization.
* No function-level profiler; the counter/per-CPU/softirq/softnet/tc/ethtool/
  capture evidence bounds the analysis.
* B4 is single-run; two forwarding VTEPs only; no three/four-VTEP extension;
  UDP has sender pacing and target softnet confounds; the 64 B result is not
  a clean ceiling; 100/1,000 wire UPDATE counts are missing; synthetic routes
  have no real endpoints.
* Namespace traversal overhead is unexecuted; the matched IPv4/IPv6 and
  static/EVPN comparisons are partial and path-limited.
* The Phase VI three-PID RSS sample and the B4 four-daemon quiescent sample
  are not equivalent; the Phase VI fourth-daemon identity is not retained.
* Host residue and pre-existing/uncertain resources are documented, not
  claimed completely restored.
* No kernel/driver/HNAT/IRQ/RPS/sysctl change, no physical router access, no
  upstream FRR work, no product integration, no merge.
