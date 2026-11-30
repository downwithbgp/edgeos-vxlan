# Phase VII case matrix (plan and status)

Acceleration state is established with all of: the `mv7` RX/TX delta versus the physical
port delta, the ER-X CPU and softirq cost, captures on the physical port and `mv7`, and the
route-removal negative control. A low CPU alone is not proof of acceleration; the HNAT FOE
state is not observable on this firmware.

| ID | Case | Path | Family/proto | Sizes | Flows / direction | Acceleration state | Status |
|---|---|---|---|---|---|---|---|
| P01h | IPv4 routed, normal TCP/UDP | A -> ER-X namespace -> B | IPv4 TCP/UDP | 64-1400 | 1/4, uni/bi | HNAT hardware bypass observed | planned |
| P01s | IPv4 routed, software path | A -> ER-X namespace -> B | IPv4 ICMP / IP-option | 64-1400 | 1/4, uni/bi | Software (`mv7` counters) | planned |
| P02h | IPv6 routed, normal TCP/UDP | A -> ER-X namespace -> B | IPv6 TCP/UDP | 64-1400 | 1/4, uni/bi | HNAT eligible (to confirm) | planned |
| P02s | IPv6 routed, software path | A -> ER-X namespace -> B | IPv6 ICMP / HbH UDP | 64-1400 | 1/4, uni/bi | Software (`mv7` counters) | planned |
| P03 | Software Linux bridge | ER-X namespace-local veth bridge | IPv4/IPv6 | 64-1400 | 1/4, uni/bi | Software; not physical transit | planned |
| P04 | Namespace traversal without VXLAN | A -> ER-X namespace -> B | IPv4/IPv6 | 64-1400 | 1/4, uni/bi | Same as P01s/P02s | planned |
| V01 | IPv4 underlay static VXLAN | Tenant A -> ER-X VTEP -> reference VTEP -> tenant B | IPv4 outer, IPv6 inner | 64-1400 | 1/4, uni/bi | Outer UDP may be HNAT; encap/decap CPU | planned |
| V02 | IPv6 underlay static VXLAN | Same with IPv6 outer | IPv6 outer/inner | 64-1400 | 1/4, uni/bi | Outer UDP may be HNAT; encap/decap CPU | planned |
| V03 | IPv6 namespace-scoped static VXLAN | ER-X research namespace VTEP | IPv6 outer/inner | 64-1400 | 1/4, uni/bi | Same as V02 | planned |
| E01 | EVPN, one remote VTEP, known unicast | Phase VI MGMTd FRR runtime | IPv6 outer, L2VNI | 64-1400 | 1/4, uni/bi | Dynamic FDB; HNAT/software TBD | planned |
| E02 | EVPN, two remote VTEPs, known unicast | Phase VI MGMTd FRR runtime | IPv6 outer, L2VNI | 64-1400 | 1/4, uni/bi | Dynamic FDB; HNAT/software TBD | planned |
| E03 | EVPN, two remote VTEPs, concurrent flows | Phase VI MGMTd FRR runtime | IPv6 outer, L2VNI | 64-1400 | 1/4, uni/bi | Dynamic FDB; HNAT/software TBD | planned |
| E04 | EVPN, two remote VTEPs, HER | Phase VI MGMTd FRR runtime | IPv6 outer, L2VNI | 64-1400 | BUM | HER copies; HNAT/software TBD | planned |
| E05 | EVPN, bidirectional active control plane | Phase VI MGMTd FRR runtime | IPv6 outer, L2VNI | 64-1400 | 1/4, bi | Dynamic FDB; HNAT/software TBD | planned |
| R01-R03 | BUM replication, 1/2/3+ destinations | ER-X VTEP -> reference VTEPs | IPv6 outer, L2VNI | 64-1400 | BUM | Aggregate vs tenant rate | planned |
| L01 | Latency under progressive load | A -> ER-X -> B | IPv4/IPv6 | 64-1400 | 1/4 | Software and HNAT cases | planned |
| A01 | Acceleration boundary | Matched eligible/ineligible flows | IPv4/IPv6 | 64-1400 | 1 | HNAT vs software | planned |

## Required result matrix mapping

* Native IPv4 routing: P01h and P01s.
* Native IPv6 routing: P02h and P02s.
* Software bridge forwarding: P03 (namespace-local; the two-port hardware switch case is
  unavailable with the single host link).
* Namespace traversal without VXLAN: P04.
* IPv4 static VXLAN: V01.
* IPv6 static VXLAN: V02 and V03.
* IPv6 EVPN known unicast: E01-E03, E05.
* IPv6 EVPN multipoint replication: E04 and R01-R03.

## Current limitations

* One host link to the ER-X; the A/B endpoints share the production LAN VLAN and its 1 GbE
  port. Unidirectional router-on-a-stick traffic uses the link's two directions; the switch
  ASIC and HNAT can hairpin same-port flows.
* The production HNAT offloads eligible TCP/UDP flows; the software path must be forced with
  ICMP or option/extension-header traffic and confirmed with `mv7` counters.
* The ER-X userspace iperf3 endpoint is CPU-bound (~147 Mbps at 1400 B, ~5 Mbps at 64 B) and
  is used only as a separately identified diagnostic.
* No debugfs, perf, ftrace or kprobes; FOE/HNAT per-flow state and hardware counters are not
  observable.
* The host is a virtio VM; the physical link speed is visible only on the ER-X port.
