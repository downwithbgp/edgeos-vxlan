# Phase VIII-A A1 static IPv6 VXLAN (HNAT enabled)

**Date:** 2026-11-30 UTC
**Topology:** host `p7v` reference VTEP `2001:db8:7a::12` (MTU 1430) ->
ER-X `vxres7` VTEP `vxe7` VNI 5001 `2001:db8:7a::1` -> tenant
`2001:db8:50::1`/`::2`; static FDB; IPv6 underlay; HNAT enabled.
The ER-X tenant uses a local veth and a userspace iperf3 endpoint, so the
endpoint cost is present in every VXLAN row.

Tenant ping: 3/3, 0% loss. The tenant TCP/UDP cases and the direct ER-X
endpoint baseline use the same ER-X userspace iperf3 endpoint; the delta is
the VXLAN encap/decap + bridge/veth path.

| Case | Offered / received | Loss | ER-X CPU |
|---|---|---:|---:|
| Direct endpoint TCP 1 flow | 439.6 / 436.1 Mbps | — | 49.6% |
| Direct endpoint UDP 64 B 50M | 38.5 / 5.38 Mbps | 0* | 69.5% |
| Direct endpoint UDP 1382 B 50M | 50.0 / 49.8 Mbps | 0% | 15.7% |
| Static VXLAN TCP 1 flow | 185.8 / 183.1 Mbps | — | 51.0% |
| Static VXLAN UDP 64 B 50M | 34.7 / 4.02 Mbps | 0* | 65.5% |
| Static VXLAN UDP 1382 B 50M | 50.0 / 49.8 Mbps | 0% | 33.0% |

\*The ER-X userspace endpoint reports 0% loss even when the received rate is
far below offered; the received rate is the usable figure for 64 B.

The TCP VXLAN path is ~2.4× the direct endpoint path (183 vs 436 Mbps); the
64 B case is endpoint-limited. The `vxe7`/`tn7` counters show the outer/inner
split (`V06-tcp1`: vxe7 170,140/24,046, tn7 24,046/170,140). This is
consistent with the Phase VII static-VXLAN result (183 Mbps IPv6 underlay).

## EVPN limitation

A fresh EVPN-controlled runtime was **not** re-staged for A1. The EVPN
dataplane is the same kernel VXLAN/bridge path measured here; the Phase VI
functional record and the Phase VII-B B4 EVPN/static comparison are retained
(FRR 10.7.1 source `f8c0b08` + `mgmt_msg` patches; VNI 5001; 233-248 Mbps
EVPN TCP; quiescent 0 FRR CPU ticks). The A/B/A window uses this static VXLAN
control; if HNAT-disabled static VXLAN is unchanged, that bounds the HNAT
effect on the locally generated VXLAN path. A fresh EVPN data point remains
a Phase VIII-B/next-window item.

Raw per-case JSON and 1 Hz ER-X monitor logs are retained in this directory.
The EdgeOS login banner is omitted from the committed text evidence.
