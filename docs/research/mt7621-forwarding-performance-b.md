# MT7621 forwarding performance, Phase VII-B: HNAT boundary and receiver-limited small packets

**Phase:** VII-B (research)
**Date:** 2026-11-30 UTC
**Branch:** `research/mt7621-forwarding-performance`
**Base:** `main` `179df585167baddafaa2bfaae075fc6012b9fbad`; Phase VII-A `1baf4a2`;
B0 evidence correction `aa91a0e`; this B1 record is the next local commit.
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), MediaTek MT7621, EdgeOS 3.0.1,
Linux `4.14.54-UBNT`.

## 1. Status and scope

Phase VII-B resolves the Phase VII-A forwarding-path ambiguities before any kernel
optimization. This record covers:

* **B0** - independent review and correction of the Phase VII-A evidence, a fresh
  production baseline and the rebuilt research topology;
* **B1** - the exact HNAT forwarding boundary, the `itf0` mechanism, controlled
  route/firewall negative tests and a bounded small-packet offered-load ramp.

B2-B5 (efficient generator/receiver and software ceiling, P03 bridge and matched
comparisons, EVPN/multipoint/latency/route generation, profiling and the final
optimization ranking) remain pending. No production configuration, route,
firewall, Route64, offload, affinity, sysctl or kernel module was changed. The
global HNAT-disabled comparison is prepared separately and has **not** been
executed; it requires maintainer authorization.

## 2. B0 evidence corrections

The Phase VII-A record is preserved. Two material corrections were made and are
recorded in
[`test/research/mt7621-performance/evidence/corrections/`](../../test/research/mt7621-performance/evidence/corrections/):

* The original `BASELINE-4-*` rows were IPv6 (`2001:db8:7a::1`), because
  `vxlan-static.sh` hard-coded the IPv6 endpoint and family 6 for both underlays.
  The helper is fixed. Corrected direct IPv4 endpoint runs (2026-11-30T00:50Z):
  TCP 510.6/506.8 Mbps, UDP 1402 B 50.0/49.8 Mbps; UDP 64 B endpoint-limited.
  The 372 Mbps IPv4 comparison is withdrawn.
* The ~224,646 `itf0` `rx_dropped` rise occurred in the ER-X userspace endpoint
  diagnostic before the HNAT matrix, not during it. All 37 Phase VII-A transit
  rows show zero `itf0`/`eth1`/`switch0.65` drop deltas. The original
  "small-packet loss is counted at `itf0`" statement is withdrawn.

The fresh B0 baseline matched H0: config SHA-256
`92aaf640...c174cd`, normalized firewall `8a2d926...`/`a792dff...`, 157/141
rules, 35 ipsets, `MemTotal` 253,192 kB, `MemAvailable` 127,700 kB, conntrack 0,
`hw_nat=1`, tenant ping 0% loss.

## 3. B1 HNAT forwarding boundary

### 3.1 Source model and observability

`itf0` is the `mtk_soc_eth` GMAC netdev. Its `rx_dropped` counter is incremented
only in `fe_poll_rx()` when `page_frag_alloc()` fails
(`drivers/net/ethernet/mediatek/mtk_eth_soc.c:1045`). It is a CPU-path RX
ring/page-pool signal, not a switch/HNAT drop counter.

The vendor HNAT is the `net/nat/hw_nat` tree. `PpeTxHandler()` (`ra_nat.c:2535`)
parses a packet that reached the binding threshold, fills the FOE entry and calls
`PpeSetEntryBind()`; `PpeRxHandler()` (`ra_nat.c:854`) only handles slow-path,
keepalive and special packets. The E50 defconfig sets
`CONFIG_RA_HW_NAT_BINDING_THRESHOLD=30`. The FOE/PPE table is **not exposed**:
`/proc/mt7621/hw_nat` is only the enable bit, `ethtool -S eth1` exposes NIC
counters only, and there is no `swconfig`. The hardware flow state is therefore
inferred from the source, the counter split, the packet-socket visibility and
the controls, not read directly.

### 3.2 First-packet and interface evidence

A 10 Mbps UDP flow (1400 B, 20 s, 17,857 packets, 0% loss) was sampled with
1 Hz counters and flow-filtered packet captures. Counter deltas:

| Counter | RX packets | TX packets |
|---|---|---|
| `mv7` (vxres7 macvlan) | +118 | +97 |
| `switch0.65` (VLAN SVI) | +4,267 | +4,268 |
| `itf0` (GMAC) | +43,012 | +42,877 |
| `eth1` (switch port) | +25,637 | +35,038 |

Packet-socket captures filtered to the flow: `mv7` and `switch0.65` captured the
first 40 packets and then timed out; `itf0`, `eth1` and the switch master saw no
steady-flow packets; `p7a` and `p7b` each captured 40. The `mv7` capture shows
the ER-X MAC rewrite: p7a's MAC to the ER-X research macvlan, then the ER-X
research macvlan to p7b. This is a same-port hairpin on the ER-X switch, not a
host-local L2 shortcut.

The steady flow is therefore not delivered to the Linux packet sockets on the
ER-X after binding, even though the `itf0`/`eth1` driver counters continue to
increment. The namespace path (`mv7`/`switch0.65`) sees only the pre-bind
fraction; the physical port sees the flow. The binding is not instantaneous at
the 30-packet threshold; the vendor rate estimator delays it, and the pre-bind
fraction is small (118 `mv7` packets of 17,857 at 10 Mbps).

### 3.3 Forwarding-decision controls

The bound flow preserves the forwarding decision made before binding:

| Control | Change | Result |
|---|---|---|
| Route before flow | `203.0.113.0/24` removed before an ICMP flow | 100% loss; restore -> 0% (5/5) |
| Route mid-flow | 50 Mbps UDP; route removed at t=10 s, restored at t=20 s | 50 Mbps, 0% loss throughout (133,925 packets) |
| Firewall before flow | `vxres7` FORWARD DROP before an ICMP flow | 100% loss; rule counted 5 packets/420 B; remove -> 0% (5/5) |
| Firewall mid-flow | 50 Mbps UDP; DROP inserted at t=10 s, removed at t=20 s | 50 Mbps, 0% loss throughout; rule counted 0 packets |

The before-flow controls prove the route/firewall changes are effective for the
software path. The mid-flow controls prove the bound hardware flow does not
re-check a later namespace route or FORWARD-policy change. This is a policy
caveat: HNAT can bypass namespace routing/firewall changes after a flow is
bound. Controls were confined to `vxres7`; production was not touched.

### 3.4 Small-packet offered-load ramp

Bounded 10 s cases, 2 s cooldown. The full 14-case table is in
[`evidence/phase7b/b1/ramp-summary.csv`](../../test/research/mt7621-performance/evidence/phase7b/b1/ramp-summary.csv);
per-case CPU/softnet data are in
[`ramp-monitor-summary.csv`](../../test/research/mt7621-performance/evidence/phase7b/b1/ramp-monitor-summary.csv).

| Size | Requested | Sent / recv Mbps | Sent / recv pps | Loss | Host `mvb7` RX | ER-X `eth1` RX/TX | Host rcv err | ER-X CPU |
|---|---|---|---|---|---|---|---|---|
| 64 | 20M | 20.0 / 19.2 | 39,057 / 37,405 | 4.2% | 375,089 | 387,239 / 386,428 | 946 | 8.7% |
| 64 | 40M | 36.8 / 7.5 | 71,945 / 14,659 | 79.5% | 149,452 | 700,113 / 700,018 | 2,663 | 9.6% |
| 64 | 80M | 36.0 / 7.4 | 70,269 / 14,450 | 78.8% | 146,265 | 679,192 / 679,073 | 1,522 | 10.0% |
| 128 | 80M | 68.2 / 19.9 | 66,629 / 19,440 | 70.1% | 202,219 | 619,655 / 620,033 | 7,546 | 12.0% |
| 256 | 80M | 80.0 / 53.4 | 39,057 / 26,090 | 32.9% | 277,088 | 393,841 / 397,752 | 15,801 | 15.5% |
| 256 | 160M | 125.2 / 31.4 | 61,118 / 15,345 | 74.2% | 158,556 | 612,170 / 618,968 | 4,891 | 12.0% |
| 512 | 160M | 160.0 / 144.6 | 39,058 / 35,295 | 9.6% | 357,225 | 394,308 / 392,535 | 4,182 | 12.1% |
| 1400 | 400M | 400.0 / 344.1 | 35,710 / 30,725 | 13.9% | 330,209 | 348,841 / 384,675 | 22,849 | 15.1% |

The lossless/low-loss cases (64 B/10M, 128 B/20M, 256 B/40M, 512 B/80M,
1400 B/200M) are 0.0-0.1% loss. The loss onset is around 20-25 kpps. The
receiver's usable rate is roughly 20-25 kpps at 64-256 B and ~35 kpps at
512-1400 B; `sent` is the actual sender rate, and the requested rates above 80M
at small sizes are capped by the sender/receiver pair.

**Localization.** In the high-loss cases the ER-X `eth1` RX/TX counters track
the offered packet count (e.g. 700,113/700,018 for 719,450 sent at 64 B/40M),
while the host `enp1s0` and `mvb7` RX counters are much lower (149,452). The
guest `UdpRcvbufErrors`/`UdpInErrors` deltas are only a small fraction of the
missing packets (2,663 of ~570k); the host `mvb7` `rx_dropped` is 0 and the
guest `softnet_stat` drop count is 0. The ER-X `itf0`/`eth1` drop,
`ethtool` `rx_overflow`/`tx_skip`, qdisc dropped/overlimit counters are 0; the
ER-X CPU is 8-15% aggregate (CPU0 5-20%), ER-X softnet drops are 0 and
time_squeeze is small. The loss is between the ER-X `eth1` egress and the guest
`enp1s0` ingress. The available guest counters cannot separate the shared
physical link, the hypervisor/virtio backend and the guest virtio RX; it is
**not** an ER-X HNAT/switch-port drop and **not** a guest UDP socket drop.

This withdraws the Phase VII-A "hardware/switch queue/port limitation" framing.
The historical `itf0` rise was the ER-X userspace endpoint diagnostic; `itf0`
drops are 0 throughout this transit ramp. The small-packet receiver limit is a
property of the current measurement host, not of the ER-X forwarding path.

### 3.5 Failures and limitations

* `u512-320m`: the client reported `unable to receive results` after 9 intervals;
  the server log shows 410 MB/344 Mbps and 49,798/357,120 lost (14%). The partial
  JSON and `ramp-failures.txt` are retained; it is not a valid performance point.
* `u64-80m-w4m`: the requested 4M receive buffer exceeds the namespace
  `rmem_max`; the control is invalid. A smaller window or a receiver-side
  capacity measurement is a B2 item.
* The host is a virtio VM; the hypervisor/virtio backend and the shared 1 GbE
  link are not observable from the guest. The guest's `enp1s0`/`mvb7` counters
  bound the loss to the receive path but cannot separate its layers.
* Single runs per cell; no median/range. FOE/per-queue/hardware counters are not
  exposed; the flow state is inferred. Target thermal and cgroup memory
  containment are unavailable; the sampler is a monitor, not containment.
* The 1 Hz sampler and single-flow cases do not characterize multi-flow
  contention; that is B3/B4 work.

### 3.6 B1 conclusions

1. The HNAT fast path is a hardware flow installed by the software path after a
   binding threshold; the FOE state is not directly observable.
2. After binding, the Linux namespace path (`mv7`/`switch0.65`) and the ER-X
   packet sockets see only the pre-bind packets; `eth1`/`itf0` driver counters
   continue. `itf0` is not a software-only indicator and its `rx_dropped` is a
   page-pool signal, not the transit-loss location.
3. The bound flow preserves the pre-bind forwarding decision and bypasses later
   namespace route and FORWARD-policy changes (0% loss in both mid-flow
   controls; the before-flow controls are 100% loss). This is a policy caveat
   for any future use of HNAT with namespace-isolated policy.
4. The Phase VII-A small-packet loss is **receiver-side** (host `enp1s0`/virtio
   path), not the ER-X HNAT/switch. The ER-X port counters, drops, overflows and
   qdisc counters are clean; the host UDP socket accounts for only a small
   fraction. The "hardware-path queue/port limitation" is withdrawn.
5. The current measurement host cannot drive the ER-X software path or receive
   small-packet rates above ~20-35 kpps. B2 must establish a verified generator
   and receiver with measured capacity before any software-forwarding ceiling
   or matched comparison is claimed.

## 4. Next phases

* **B2** - efficient generator/receiver (pktgen/iperf3 UDP or a second host
  port), independent capacity measurement, software-forwarding ceiling.
* **B3** - P03 bridge repair, matched forwarding comparisons, per-CPU
  distribution and P03 disposition.
* **B4** - qualified Phase VI EVPN runtime, E01-E05, multipoint, latency and
  batched route generation.
* **B5** - profiling/optimization ranking, the separate global HNAT comparison
  procedure and rollback, exact cleanup and final report/commit.

The global HNAT-disabled comparison procedure is a separate deliverable for
maintainer authorization; no global change has been executed.

## 5. Evidence and references

* [`test/research/mt7621-performance/evidence/phase7b/b1/`](../../test/research/mt7621-performance/evidence/phase7b/b1/)
  - boundary/firewall/negative controls, first-packet captures, 14-case ramp
  JSONs/summaries, failed-case note and checksums; the detailed B1 README is in
  that directory.
* [`test/research/mt7621-performance/evidence/corrections/`](../../test/research/mt7621-performance/evidence/corrections/)
  - B0 corrected IPv4 baseline and monitor-summary audit.
* Phase VII-A: [`mt7621-forwarding-performance.md`](mt7621-forwarding-performance.md).
* Prior records: [`frr-mips-stabilization.md`](frr-mips-stabilization.md),
  [`evpn-physical-erx.md`](evpn-physical-erx.md),
  [`evpn-kernel-capabilities.md`](evpn-kernel-capabilities.md).
