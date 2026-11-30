# MT7621 forwarding performance, Phase VII-B: HNAT boundary, EVPN runtime and optimization readiness

**Phase:** VII-B (research)
**Date:** 2026-11-30 UTC
**Branch:** `research/mt7621-forwarding-performance`
**Base:** `main` `179df585167baddafaa2bfaae075fc6012b9fbad`; Phase VII-A `1baf4a2`;
B0 evidence correction `aa91a0e`; B1 `c18e81c`; B2 `bbf7888`; B3 `b6e5a9c`;
B4 `39b46f2`; B5 `ad287d9`; the final-review commit follows.
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), MediaTek MT7621, EdgeOS 3.0.1,
Linux `4.14.54-UBNT`.

## 1. Status and scope

Phase VII-B resolves the Phase VII-A forwarding-path ambiguities before any kernel
optimization. This record covers:

* **B0** - independent review and correction of the Phase VII-A evidence, a fresh
  production baseline and the rebuilt research topology;
* **B1** - the exact HNAT forwarding boundary, the `itf0` mechanism, controlled
  route/firewall negative tests and a bounded small-packet offered-load ramp;
* **B2** - an IP-option UDP generator, the matched HNAT control, the software
  path ceiling and the generator/receiver capacity;
* **B3** - the P03 bridge disposition, the veth bridge baseline, the matched
  native/VXLAN/veth-bridge comparisons and the per-CPU distribution;
* **B4** - the qualified Phase VI MGMTd runtime, E01-E05, the matched static
  control, multipoint HER/withdrawal, latency under load and persistent GoBGP
  API route generation;
* **B5** - profiling/optimization readiness, the separate global HNAT
  comparison procedure, cleanup and the final report.

Phase VII-B is complete. A final-review record consolidates Phase VII and
corrects the B4/B5 final-summary readings; see
[the final review](mt7621-forwarding-performance-final-review.md). No
production configuration, route, firewall, Route64, offload, affinity, sysctl
or kernel module was changed. The global HNAT comparison procedure is
prepared separately and has **not** been executed; it requires maintainer
authorization.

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
5. The current measurement host cannot receive small-packet rates above ~32 kpps.
   B2 established a verified generator and the software ceiling: 64 B ~27k pps
   (`itf0` page pool), 1400 B 20k pps clean, HNAT 58k pps at the ER-X. Matched
   comparisons remain B3.

## 4. B2 efficient generator and software forwarding ceiling

### 4.1 Generator and matched control

The host has `gcc` and `iperf3` but no packaged `hping3`/`nping`/`tcpreplay`/`scapy`.
A small C generator, [`test/research/mt7621-performance/udpgen.c`](../../test/research/mt7621-performance/udpgen.c),
sends UDP with `sendmmsg` and an optional IPv4 record-route option; the option is
HNAT-ineligible in the vendor parser. The no-option mode is the matched HNAT
control. The generator is unconnected (per-message destination), so the p7b's
ICMP port-unreachable cannot abort it. Build:
`gcc -O2 -Wall -Wextra -o udpgen udpgen.c`.

Matched probe, 1,000 pps, 3 s, 64 B, 2,999 packets:

| Mode | `mv7` RX/TX | `switch0.65` RX/TX | p7b `mvb7` RX |
|---|---|---|---|
| record-route option | +3,009 / +3,007 | +3,047 / +3,063 | +3,005 |
| no option (HNAT) | +43 / +41 | +581 / +593 | +3,004 |

The option mode traverses the ER-X research namespace; the no-option control
bypasses it. A pktgen 2.75 IPsec probe (5,000 packets, 128 B, 2,000 pps) sent
all packets to p7b but bypassed `mv7` (+48); the pktgen IPsec flag is not a
reliable software-path trigger, and the pktgen module/device were removed.

### 4.2 Software-path ramp and ceiling

10 s per case; the full table is
[`evidence/phase7b/b2/b2-summary.csv`](../../test/research/mt7621-performance/evidence/phase7b/b2/b2-summary.csv).
The first five `opt-*` cases lost their per-case ER-X counter files during a
transient SSH-collection failure; their `switch0.65`/`itf0`/`eth1`/CPU/softnet
values come from the continuous 1 Hz monitor. Their `mv7` counters are missing;
the later `opt-80k`, `opt-max` and `opt-1400` cases retain `mv7` and confirm
the path.

| Case | Offered pps | Software pps / `mv7` | `itf0` RX dropped | CPU agg / CPU0 / CPU3 | p7b `mvb7` RX |
|---|---|---|---|---|---|
| opt-20k | 19,992 | 20,050 | 0 | 39.5 / 54.9 / 71.7 | n/a* |
| opt-40k | 39,627 | 26,616 | 130,796 | 47.7 / 63.5 / 85.2 | n/a* |
| opt-80k | 67,541 | 27,057 | 405,369 | 46.9 / 70.9 / 82.6 | 139,866 |
| hnat-20k | 19,995 | `mv7` +22 | 0 | 8.5 / 8.4 / 12.3 | 199,969 |
| hnat-40k | 39,497 | `mv7` +22 | 0 | 13.5 / 9.0 / 16.5 | 319,162 |
| opt-1400-20k | 19,981 | `mv7` +199,810 | 0 | 33.7 / 38.5 / 65.4 | 199,806 |
| opt-max-64 | 54,132 | `mv7` +138,192 | 132,597 | 45.0 / 64.8 / 76.4 | 64,526 |
| hnat-max-64 | 58,244 | `mv7` +71 | 0 | 16.8 / 19.1 / 21.3 | 73,791 |

\*The host `mvb7` counter was not retained for the five early cases; the later
HNAT controls provide the receiver measurement.

The 64 B software path plateaus at ~**27k pps** (`switch0.65` 26.6k at 39.6k
offered, 27.1k at 67.5k, 27.7k at the 54k max) while `itf0` `rx_dropped` grows
by 13.1k pps at 40k offered and 40.5k pps at 67.5k. Processed + dropped matches
the generator count (270,566 + 405,369 = 675,935 vs 675,449 sent). The `itf0`
drop is `page_frag_alloc()` failure in `fe_poll_rx()` (`mtk_eth_soc.c:1045`),
the CPU-path RX ring/page-pool limit, not the HNAT/switch. The softnet `dropped`
counter matches the `itf0` `rx_dropped`; `time_squeeze` is 3,913 at opt-40k and
4,381 at opt-80k. CPU0 and CPU3 carry the software path (CPU3 85.2% at opt-40k,
82.6% at opt-80k); the aggregate ~47% hides the per-logical saturation.

At 1400 B the software path handles 10k/20k pps with zero `itf0` drops and
`mv7` = generator count (100,020 and 199,810); the 20k case is 33.7% aggregate
CPU. The 64 B page-pool limit, not the byte rate, is the ceiling. The HNAT
controls (`hnat-*`) show `mv7` +21-54, zero `itf0` drops and 8-17% CPU; the HNAT
path forwards 58,244 pps at the ER-X without `itf0` drops.

### 4.3 Generator and receiver capacity

* Generator: 58,244 pps max (5 s, 64 B, no option); 54,132 pps with the option;
  the 80k target produced 67,541 pps. The host `enp1s0` TX counters and
  `tx_queue_0_packets` follow the generator; qdisc dropped 0; `enp1s0` has no TX
  checksum/TSO/GSO and one 256-entry virtio queue.
* Receiver: p7b `mvb7` RX 20,015/99,964/199,969/319,162 at 2k/10k/20k/40k and
  73,791 at the 58k max case. The receiver is ~32k pps at 40k offered and
  non-linear at 58k; `enp1s0` `rx_queue_0_drops` is 0; the missing frames are
  before the guest netdev (virtual link/hypervisor/virtio), as in B1.
* The shared 1 GbE link is not saturated (58k x 113 B ~ 52 Mbps); the p7b
  virtio/hypervisor and the `itf0` page pool are the relevant limits.

### 4.4 Conclusions and limitations

1. The 64 B software path plateaued at ~27k pps on this receiver/path,
   limited by the `itf0` RX page pool/softnet backlog; this is a path-specific
   plateau, not a clean device-independent PPS ceiling. The 1400 B path
   handles 20k pps clean; the HNAT path handles 58k pps with zero `itf0`
   drops.
2. The measurement host receiver is ~32k pps at 64 B; the 64 B plateau is
   below it but remains path-specific. The 1400 B software path is at least
   20k pps and is receiver/generator-limited in this run.
3. The Phase VII-B optimization target for the software path is the `itf0` RX
   page pool/NAPI/backlog, not the HNAT path. Matched static/VXLAN/EVPN
   comparisons and P03 remain B3.
4. Limitations: the five early `opt-*` cases lack per-case `mv7`/host counters;
   the monitor `switch0.65`/`itf0`/CPU/softnet are used. Single runs; the p7b
   virtio/hypervisor is unobservable; the p7b has no socket on UDP 9999 (ICMP
   rate-limited); the generator's `sendmmsg` rate is the socket-accepted rate;
   the ER-X counters are the wire rate.

## 5. B3 P03 bridge disposition

### 5.1 Controlled test

The Phase VII-A P03 setup left `198.51.100.1/32` and the route
`198.51.100.0/24 dev mv7` on the `mv7` macvlan while `br7` had no IP. The
controlled test moved the address/route to the bridge: `br7` IP
`198.51.100.1/24`; `mv7` 198.51.100.1/32 and the route removed; `mv7` and
`veth7` as `br7` ports; `vxres7b` `veth7p` `198.51.100.50/24`; `stp 0`,
`forward_delay 0`, `vlan_filtering 0`. The reproducible script is
[`test/research/mt7621-performance/p03-bridge.sh`](../../test/research/mt7621-performance/p03-bridge.sh).

### 5.2 Result

The bridge membership, VLAN filtering and FDB are correct: `mv7`/`veth7` are
VLAN 1 forwarding ports, the `veth7p` MAC is learned on `veth7`, and the
`vxres7b` -> `br7` ping is 0% (3/3). The p7a ARP for `198.51.100.50` resolves
to the `veth7p` MAC, but the p7a ICMP is 100% loss (5/5). The `mv7` FDB learns
the host/production MACs (redacted) and the `mv7` permanent MAC, but not the
p7a research MAC; the `mv7` macvlan bridge port does not bridge/learn the
external p7a traffic. The P03 physical-ingress bridge is a macvlan bridge-port
limitation in the vendor 4.14 kernel, not a VLAN/FDB/bridge-membership,
namespace-connectivity, firewall or host-shortcut issue. The veth-only bridge
side is valid and is the software-bridge baseline; the topology difference is
recorded.

The test restored the `mv7` 198.51.100.1/32 and the route; the p7a -> p7b
`203.0.113.2` path is 0% (3/3). No production configuration changed.

### 5.3 Veth bridge baseline

The veth-only bridge (two veth pairs, `br7`, `vxres7b`/`vxres7c`) is the valid
software-bridge baseline after the `mv7` macvlan-port blocker. With the ER-X
endpoints (`vxres7b` 198.51.100.50, `vxres7c` 198.51.100.51), `br7` `stp 0`/
`vlan 0`, and the 1 Hz sampler:

| Case | Sent / received | Loss | Host / remote CPU | ER-X CPU |
|---|---|---|---|---|
| TCP 1 flow | 614.6 / 613.0 Mbps | — | 94.5 / 66.9% | 53.0% |
| UDP 1400 B, 50 Mbps | 50.0 / 50.0 Mbps | 0% | 69.1 / 32.6% | 53.0% |
| UDP 64 B, 50 Mbps | 3.84 / 3.84 Mbps | 0% | 99.3 / 48.0% | 53.0% |

The bridge ping is 0% (3/3); the veth ports carry the traffic. The ER-X CPU is
53.0% aggregate (CPU0 49.4, CPU1 54.3, CPU2 47.9, CPU3 60.2); `NET_RX` delta
162,852; softnet dropped 0, time_squeeze 1,424. The veth bridge is
namespace-local; the physical p7a ingress via `mv7` remains blocked (5.2).

### 5.4 Matched comparisons and per-CPU

* Native software IPv4 (B2 IP-option): 64 B ~27k pps path-specific plateau,
  1400 B 20k pps; the `itf0` page-pool/softnet limit; CPU0/CPU3.
* Native HNAT (B2 no-option): 58,244 pps at the ER-X, zero `itf0` drops;
  CPU 8-17%.
* Veth bridge: TCP 614/613 Mbps, UDP 1400 50 Mbps, UDP 64 3.84 Mbps; CPU 53%
  aggregate (CPU0/1/2/3 49/54/48/60); the ER-X endpoints.
* Static VXLAN (Phase VII-A): TCP 183/214 Mbps, UDP 50 Mbps, 64 B
  endpoint-limited; the ER-X userspace endpoint; CPU 16-66%.
* Per-CPU: the software path is CPU0/CPU3-heavy; the HNAT is low; the veth
  bridge spreads across the four logical CPUs; the aggregate hides the
  per-logical distribution. The paths are not exchangeable: the native
  software/HNAT are physical p7a-p7b transit with the host receiver; the veth
  bridge is namespace-local with ER-X endpoints; the VXLAN uses the ER-X
  userspace endpoint. No isolated incremental cost is claimed.

### 5.5 B3 conclusions and limitations

1. P03 is a macvlan bridge-port limitation, not a VLAN/FDB/bridge-membership
   error: the veth side forwards (0% to `br7`), the p7a ARP resolves, but the
   p7a research MAC never reaches the `mv7` FDB and the external ICMP path
   fails. The veth-only bridge is the valid software-bridge baseline.
2. The veth bridge forwards TCP 614/613 Mbps, UDP 1400 50 Mbps and UDP 64
   3.84 Mbps at the ER-X endpoints; the CPU is 53% aggregate with the four
   logical CPUs at 49/54/48/60% and softnet dropped 0/time_squeeze 1,424.
3. The matched comparison set is the B2 native software/HNAT, the veth bridge
   and the Phase VII-A static VXLAN; the paths differ in endpoint and physical
   transit, so the record states the comparisons without claiming isolated
   incremental costs.
4. The per-CPU evidence separates the software path (CPU0/CPU3-heavy), the
   HNAT (low) and the bridge (spread across the logical CPUs); the aggregate
   device percentage understates individual logical CPU load.
5. Limitations: one host link; the veth bridge is namespace-local; the VXLAN
   uses the ER-X userspace endpoint; the P03 physical ingress is blocked;
   single runs; the ER-X endpoints are CPU-bound. B5 remains.

## 6. B4 qualified EVPN runtime and matched forwarding

> **Final-review correction (2026-11-30).** The deployed payload is the
> stripped `minimal-mgmt-stabilized-stripped` archive (69 regular files + 17
> symlinks = 86 files; 16 dirs; 102 tar entries; archive `128fb825…`); the
> unstripped hashes in §6.1 are build provenance, not the deployed payload.
> The 18,108 kB is four-daemon `VmRSS` at quiescence, not PSS; the Phase VI
> 33,680 KiB is a three-PID sample; the sets are not equivalent. A/B are the
> two forwarding VTEPs; GoBGP is a control-plane route source (`flood: -`).
> The static/EVPN difference is single-run, not statistical or an intrinsic
> benefit; no precise absence of dataplane overhead is claimed. The 64/1400 B
> figures are UDP payloads; offered/received pps and target-side softnet/
> time_squeeze are in the final review; sender pacing and target pressure are
> both present; no clean PPS ceiling is claimed. The retained HER pcaps have
> 20/21 outer frames; the earlier 40/42 was a derived-count discrepancy, not
> forwarding loss; the under-load A 0/35,711 result stands. The 8/75/702 ms
> are API prep+submit, not ER-X convergence. The target has
> `tcpdump`/`tc`/`ethtool`; no function-level profiler. See the
> [final review](mt7621-forwarding-performance-final-review.md), the B4
> `runtime-identity.txt` and `replication-analysis.txt`; the original
> measurements are unchanged.

### 6.1 Runtime, topology and verification

The corrected Phase VI MGMTd build was reused unchanged: FRR 10.7.1, source
`f8c0b08` plus patches `d9f798d7f`/`cf43a6285`; zebra `2648f6cc…`, bgpd
`27d87a56…`, mgmtd `eb1772f6…`, staticd `2bdd4a27…`, vtysh `afde8580…`,
`libfrr` `c86f4fdf…` and `libmgmt_be_nb` `06f5a2a7…`. The 69-file payload was
staged at `/root.dev/vxres-20261130/root` and its SHA-256 manifest verified.

Topology: ER-X `vxres7`, `mv7` `2001:db8:7a::1/128`/`7b::1/128`, bridge
`bre7`, VXLAN `vxe7` VNI 5001 local `2001:db8:7a::1`, tenant `tne7-p`
`2001:db8:60::1/64`; reference A/B FRR 10.7.1 on host `p7a`/`p7b`
(`2001:db8:7a::2`/`7b::2`, tenants `::2`/`::3`); GoBGP 3.37.0 at
`2001:db8:7a::14`. Verification: three EVPN neighbors Established, dynamic
remote VTEPs/FDB, tenant ICMPv6 0% each way, no SIGBUS/`NB_OP_CHANGE`/`BE-client`
loop. Quiescent FRR over 21 s: **0 CPU ticks** in mgmtd/zebra/staticd/bgpd,
aggregate RSS 18,108 kB, `MemAvailable` 107,692–107,848 kB, log 16 kB.

### 6.2 E01-E05 and the matched static control

Ten-second cases; the ER-X iperf3 endpoint is a userspace process that
saturates one logical CPU, so the device aggregate is not endpoint capacity.
CPU is the ER-X device aggregate and the four logical CPUs; softnet is
drop/time_squeeze delta. The full set is in the B4 `summary.csv` files.

| Case | Offered / received | Loss | ER-X CPU (CPU0/1/2/3) | Softnet drop/squeeze |
|---|---|---:|---|---|
| E01 TCP1 ER-X→A (one VTEP) | 233.76 / 233.65 Mbps | — | 42.8 (47.6/37.4/60.9/25.4) | 0 / 3,082 |
| E02 TCP1 ER-X→B | 247.78 / 247.64 Mbps | — | 41.2 (44.9/32.8/29.3/57.8) | 0 / 2,846 |
| E02 TCP1 A→ER-X | 206.00 / 202.95 Mbps | — | 52.6 (54.5/41.8/38.2/75.8) | 0 / 3,735 |
| E03 TCP1 concurrent | 161.82 + 154.04 Mbps | — | 54.9 (61.4/41.3/58.7/58.2) | 0 / 4,692 |
| E05 TCP1 bidirectional | 144.27 + 146.67 Mbps | — | 67.5 (70.7/61.3/62.2/75.8) | 0 / 5,392 |
| E01 UDP1400 100M A→ER-X | 99.99 / 82.10 Mbps | 17.9% | 55.3 (57.8/31.3/78.5/53.6) | 21,283 / 3,681 |
| E01 UDP64 10M A→ER-X | 10.00 / 5.80 Mbps | 42.0% | 57.5 (74.8/74.6/44.0/36.6) | 11,255 / 4,854 |
| Static TCP1 ER-X→A | 209.01 / 208.84 Mbps | — | 41.5 (36.9/37.6/52.4/39.2) | 0 / 2,969 |
| Static TCP1 A→ER-X | 188.18 / 185.56 Mbps | — | 54.3 (49.8/42.0/78.7/46.7) | 0 / 3,644 |
| Static UDP1400 100M A→ER-X | 99.99 / 72.17 Mbps | 27.8% | 46.1 (26.1/35.6/76.7/46.1) | 23,916 / 2,280 |

The static control installed the same VNI/bridge/tenant and equivalent
remote FDB entries manually with FRR stopped. EVPN TCP is 10-20% higher
than static; the difference is within the session's single-run/thermal
variance. The static UDP row uses the default iperf3 pacing while the EVPN
pacing control uses `--fq-rate`. No isolated incremental control-plane cost
is claimed; the quiescent sample bounds any steady-state FRR cost below the
sampler resolution, not to a hard zero.

### 6.3 Small-packet and offered-load behavior

The host iperf3 UDP sender is bursty. At 1400 B it offers 8.9/17.9/35.7 kpps
at 100/200/400 Mbps; the ER-X receives 7.0/2.5/2.0 kpps with 33,737/166,735/578,477
softnet drops. Finer pacing reduces the loss: `--fq-rate 100M` gives
88.14/99.99 Mbps (11.9%) versus 77.86 Mbps (22.1%) without it. The 64 B ramp
loses 35.9/73.3/89.3% at 10/20/40 Mbps. The loss is pacing/queue limited, not
a clean forwarding ceiling. TCP is ACK-paced: 4-flow A→ER-X reaches
294.26/285.98 Mbps with 98 softnet drops and 6,037 time_squeeze, the best
EVPN software-path figure. The ER-X userspace UDP sender is itself CPU-bound
(46.9 Mbps at 1400 B, 2.86 Mbps at 64 B), so ER-X→host UDP rows are
endpoint-limited.

### 6.4 Multipoint replication and withdrawal

Twenty BUM requests from the ER-X tenant produced outer VXLAN copies A=40,
B=42 with two remote VTEPs; with B withdrawn, A=42 and B=0. The counts are
observed outer copies, approximately two per request per VTEP; the bridge
multicast flood plus the all-zero VXLAN entry mean this is not a clean
one-copy metric.

Under controlled load (ER-X→A and ER-X→B UDP 20M/1400 B, 20 s; B bgpd
stopped at t=10 s), the A receiver log records **20.0 Mbps for 20 s,
0/35,711 lost (0%, 47.7 MB)**. The B receiver log falls to 0.00 bits/sec and
the B client control connection ends with `select failed`; the ER-X VNI during
the event shows A and the GoBGP VTEP only. Forwarding through the remaining A
VTEP was preserved; the withdrawn B VTEP's forwarding was removed. The B-side
per-flow loss is inferred from the VNI/FDB removal and the broken control
connection, not a completed client JSON.

### 6.5 Latency under load

Endpoint-to-endpoint ICMPv6 (A tenant → ER-X tenant), 50 packets at 20 ms;
RTT only.

| Window | Loss | Median | p95 | p99 | Max |
|---|---:|---:|---:|---:|---:|
| Idle | 0% | 0.738 ms | 0.916 ms | 1.070 ms | 1.100 ms |
| 50 Mbps UDP load | 0% | 1.015 ms | 2.040 ms | 5.190 ms | 15.600 ms |
| 100 Mbps UDP load | 0% | 0.705 ms | 0.871 ms | 0.931 ms | 1.280 ms |
| After load | 0% | 0.950 ms | 1.140 ms | 1.710 ms | 2.090 ms |

The 100 Mbps UDP load is drop-heavy at the ER-X, so the ping path was not
congested there; the 50 Mbps row is the meaningful loaded tail.

### 6.6 Efficient EVPN route generation

A persistent GoBGP 3.37.0 API client (`evidence/phase7b/b4/routegen/`) adds
EVPN type-2 MAC/IP routes over one gRPC connection; it was validated against
a local GoBGP RIB without the ER-X (10 add/withdraw, local RIB 10/0, 8 ms).
One type-3 IMET route for `2001:db8:7a::14` is added once so the remote VTEP
has a flood entry. The route target must be **transitive** (`RT:65010:5001`);
a non-transitive RT (`UNK:64,2`) was rejected by the ER-X VNI.

| N | Prep | API submit | First poll | VNI MACs | EVPN RIB | FDB lines | Synthetic FDB | MemAvailable | BGP wire |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 4 ms | 8 ms | 1 s | 13 | 21 | 43 | 10 | 108,648 kB | 10 UPDATEs / 6.75 ms |
| 100 | 6 ms | 75 ms | 1 s | 103 | 111 | 313 | 100 | 108,556 kB | not captured |
| 1,000 | 34 ms | 702 ms | 1 s | 1,003 | 1,010 | 3,013 | 1,000 | 105,968 kB | not captured |

Withdrawals took 8/77/645 ms; the synthetic FDB returned to 0 each time. The
1,000-route real-tenant pings were 3/3 to A and 3/3 to B, 0% loss. The counts
are different objects: VNI MACs include local/real/synthetic; the EVPN RIB is
the global best-route count; FDB lines include self/permanent/all-zero;
"synthetic FDB" is the unique `dst 2001:db8:7a::14` entries. A bridge-master
count was captured only at base (18 lines), not at peak. The first poll is a
1 s upper bound. The 100/1,000 wire UPDATE counts are not available because
the initial capture filter (`tcp port 1179`) missed the established connection;
the 10-route capture uses `tcp port 179 or 1179`.

### 6.7 B4 conclusions and limitations

1. The qualified runtime is functional and stable: MGMTd/ZAPI/EVPN/FDB/tenant
   work with no target defect; quiescent FRR cost is below sampler resolution.
2. EVPN TCP is 232-248 Mbps single-flow and 294 Mbps 4-flow; E03/E05 aggregate
   ~316/291 Mbps. The ER-X software path is the bottleneck; the aggregate CPU
   hides the endpoint's single-core saturation and the per-logical spread.
3. No obvious steady-state FRR forwarding penalty was observed in the tested
   static/EVPN configurations; the single-run point estimates do not establish
   a statistical difference, an intrinsic EVPN benefit, or a precise absence
   of dataplane overhead. UDP has both sender pacing and target-side softnet/
   time_squeeze; the 64 B EVPN result is not a clean PPS ceiling.
4. HER reaches both VTEPs; a one-VTEP withdrawal stops the withdrawn
   destination and preserves the remaining A path (20 Mbps, 0/35,711 lost
   under load). The B-side per-flow loss is inferred, not measured from a
   completed client JSON.
5. Latency is 0.74 ms median idle, 0% loss, with a 5.2 ms p99/15.6 ms max tail
   under 50 Mbps UDP load and full recovery after load reduction.
6. The persistent API adds 10/100/1,000 routes in 8/75/702 ms; the ER-X
   imports and programs the kernel FDB within the first 1 s poll; 1,000 routes
   leave 106 MB `MemAvailable`. The 100/1,000 wire UPDATE counts and the peak
   bridge-master count are not retained.
7. Limitations: single runs; two VTEPs only (no three/four-VTEP extension);
   the host is a virtio VM with a shared 1 GbE link and ~32 kpps receiver; the
   ER-X endpoint is CPU-bound; the target has no function-level profiling;
   no kernel, driver, global HNAT, IRQ, RPS or sysctl change was made.

## 7. B5 profiling/optimization readiness and cleanup

### 7.1 Target profiling readiness

The target has no `perf`, `oprofile`, `gdb`, `strace` or `valgrind`; no
`perf_event_paranoid`, `/sys/kernel/debug`, tracing or `/proc/config.gz`.
`/proc/kallsyms` is readable as root, and Python 2.7 is present. The target
**does** have `/usr/sbin/tcpdump`, `/sbin/tc` and `/sbin/ethtool`, which
supersedes the earlier Phase VI statement that none of them existed on this
image.

Existing instrumentation is counter/queue level: `/proc/stat`,
`/proc/interrupts`, `/proc/softirqs`, `/proc/net/softnet_stat`,
`/proc/net/dev`, `ethtool -S`, `tc -s`, packet capture, FRR `show` and
`/proc/mt7621/hw_nat`. There is no function-level profiler. Function-level
hot paths would need a cross-built `perf`/oprofile/gdb/strace or a kernel with
perf events/ftrace/kprobes and debug symbols; that is a kernel/tooling change
outside this authorization and was not made. The inventory is in
[`evidence/phase7b/b5/profiling-capabilities.txt`](../../test/research/mt7621-performance/evidence/phase7b/b5/profiling-capabilities.txt).

### 7.2 Optimization ranking

`evidence/phase7b/b5/optimization-ranking.md` gives the full table; the
ranking by demonstrated relevance, benefit, work, reversibility, production
impact and measurement is:

1. `itf0` RX page pool/NAPI/softnet backlog: B2 64 B ~27k pps with
   `page_frag_alloc` drops; B4 softnet/time_squeeze. High software-path
   relevance; driver/NAPI work; reversible; high production impact; 64 B
   ramp plus `itf0`/softnet.
2. RPS/IRQ affinity and per-CPU distribution: B4 CPU0/2/3 40-80% with
   softnet; Ethernet IRQ on CPU0, RPS 0xe. High; sysctl/IRQ work; reversible;
   high production impact; per-CPU/interrupt/softnet.
3. VXLAN GSO/GRO/offload/queueing: B4 TCP 232-294 Mbps; UDP bursts and
   softnet; no hardware VXLAN offload. Medium; kernel/driver work; low
   reversibility; high production impact; EVPN TCP/UDP plus `tc`/`ethtool`.
4. Traffic generator/receiver methodology: ER-X userspace endpoint, virtio
   VM, shared 1 GbE and ~32 kpps receiver; UDP pacing. High measurement
   relevance; paced generator/second host; high reversibility; low production
   impact.
5. Global HNAT comparison: the acceleration/policy boundary; maintenance
   window; high reversibility; high production impact; the procedure below.
6. Function-level profiling tooling: absent; visibility only; tooling/kernel
   work; medium; low production impact.

No claim is made that GSO, checksum offload, memory bandwidth or skb copying
is the dominant bottleneck; the evidence is counter/per-CPU/softirq/softnet/
path level.

### 7.3 Global HNAT comparison

The current configuration is `set system offload hwnat enable` and
`set system offload ipsec enable`; `show ubnt offload` reports IPSec and
HWNAT loaded; `/proc/mt7621/hw_nat` is 1; conntrack was 813/262,144 at
capture. The separate
[`hnat-global-comparison-procedure.md`](hnat-global-comparison-procedure.md)
contains the exact disable/enable commands, the commit/save sequence, the
expected module behavior, production/Route64/management effects, the targeted
rollback (not a blind full-config restore), post-restore verification and the
test matrix. It is **prepared, not executed**, and requires explicit
maintainer authorization.

### 7.4 Cleanup and production restoration

Removed: ER-X `vxres7`, `/root.dev/vxres-20261130`, the FRR daemons, iperf3
and the research `/tmp` files; host `p7a`/`p7b` (with the EVPN/tenant
objects), GoBGP 3.37.0, the reference FRR, iperf3 and the B4 config/run/log
files. Preserved: production config/BGP/Route64/firewall/interfaces/
management; the 15 unrelated `sadr-*` host namespaces; the pre-existing host
`vxlan903`/`vxlan900c` and the earlier `frr-mips-lab`/`zt` lab processes; the
preserved Phase VI build. The host `/tmp` reference-FRR library subdirectory
remains root-owned (the host's recursive-deletion sandbox refused it); it is
not running and not a production resource. The raw cleanup is
`evidence/phase7b/b5/cleanup-raw.txt`. The committed B5 production
verification is sanitized (addresses/prefixes/BGP peers/host and other-service
addresses are placeholders; the raw self-matching process line is removed);
the config/firewall/hw_nat/memory/NAND measurements are retained. The host
ownership/residue table and the no-complete-host-restoration qualification
are in the [final review](mt7621-forwarding-performance-final-review.md) §9
and the B5 README.

| Check | Result |
|---|---|
| `/config/config.boot` | `92aaf640…c174cd`, 51,840 B |
| Normalized firewall IPv4 / IPv6 | `8a2d926…` / `a792dff…`; 157/141 `-A` rules; 35 ipsets |
| Production BGP | 2 neighbors, 1 Established, 1 Active (H0 match) |
| `hw_nat` / `show ubnt offload` | 1; IPSec and HWNAT loaded; `set system offload hwnat enable` / `ipsec enable` |
| Research namespace/processes | no `vxres7`; runtime absent; no B4 FRR/iperf3 |
| `MemAvailable` / NAND free / `/tmp` free | 132,096 kB / 127,864 kB / 126,508 kB |
| Production interfaces/routes | switch0/eth0-4/switch0.* present; production routes unchanged |
| Conntrack | 1,176 / 262,144 |
| Host | `p7a`/`p7b` absent; 15 `sadr-*` preserved; no B4 gobgpd/b4ref/iperf3; `enp1s0` production |

### 7.5 B5 conclusions and remaining limitations

1. No function-level profiler is available; the counter/per-CPU/softirq/
   softnet/tc/ethtool/capture set bounds the analysis, and no GSO/checksum/skb
   dominance claim is made.
2. The defensible Phase VIII first target is the software receive path
   (`itf0` page pool/NAPI/softnet), then CPU/IRQ distribution, then VXLAN
   encap/decap/queueing; the generator/receiver and HNAT comparison are
   prerequisites/controls.
3. The global HNAT comparison procedure is prepared and not executed; it
   requires maintainer authorization.
4. Cleanup restored the production to H0 and removed the B4-owned research
   resources; the `sadr-*` namespaces and the pre-existing host lab links/
   processes were preserved. The host pre-existing/residual resources are
   documented; complete host restoration is not claimed.
5. Remaining limitations: no function-level profiling; the host residual
   library subdirectory and pre-existing lab resources; the B4 measurement
   limits (single runs, two VTEPs, UDP pacing/endpoint, host virtio/1 GbE).
6. B4 is `39b46f2`; this B5 record is the current local commit. Validation:
   `test/run.sh` ALL TESTS PASSED; `git diff --check`; the B4 and B5 evidence
   checksums; the committed route generator builds. No push or merge.

## 8. Evidence and references

* [`test/research/mt7621-performance/evidence/phase7b/b1/`](../../test/research/mt7621-performance/evidence/phase7b/b1/)
  - boundary/firewall/negative controls, first-packet captures, 14-case ramp
  JSONs/summaries, failed-case note and checksums; the detailed B1 README is in
  that directory.
* [`test/research/mt7621-performance/evidence/phase7b/b2/`](../../test/research/mt7621-performance/evidence/phase7b/b2/)
  - generator/probe, `b2-summary.csv`, generator outputs, notes and checksums;
  the detailed B2 README is in that directory.
* [`test/research/mt7621-performance/evidence/phase7b/b3/`](../../test/research/mt7621-performance/evidence/phase7b/b3/)
  - P03 and veth bridge state/diag/JSON/summary, README and checksums; the
  detailed B3 record is in that directory.
* [`test/research/mt7621-performance/evidence/phase7b/b4/`](../../test/research/mt7621-performance/evidence/phase7b/b4/)
  - qualified EVPN runtime, E01-E05, static control, HER/withdrawal, latency
  and route-generation summaries/CSVs, scripts, API generator, README and
  checksums; the detailed B4 record is in that directory.
* [`test/research/mt7621-performance/evidence/phase7b/b5/`](../../test/research/mt7621-performance/evidence/phase7b/b5/)
  - target profiling inventory, HNAT state, optimization ranking, cleanup raw,
  production verification, README and checksums.
* [`hnat-global-comparison-procedure.md`](hnat-global-comparison-procedure.md)
  - the separate global HNAT comparison procedure; prepared, not executed.
* [`mt7621-forwarding-performance-final-review.md`](mt7621-forwarding-performance-final-review.md)
  - the Phase VII final review, consolidated findings and corrections.
* [`test/research/mt7621-performance/p03-bridge.sh`](../../test/research/mt7621-performance/p03-bridge.sh)
  - the reproducible P03 test/restore script.
* [`test/research/mt7621-performance/b3-veth-bridge.sh`](../../test/research/mt7621-performance/b3-veth-bridge.sh)
  - the reproducible veth bridge baseline script.
* [`test/research/mt7621-performance/udpgen.c`](../../test/research/mt7621-performance/udpgen.c)
  - the C `sendmmsg` IP-option generator used for the B2 software path.
* [`test/research/mt7621-performance/evidence/corrections/`](../../test/research/mt7621-performance/evidence/corrections/)
  - B0 corrected IPv4 baseline and monitor-summary audit.
* Phase VII-A: [`mt7621-forwarding-performance.md`](mt7621-forwarding-performance.md).
* Prior records: [`frr-mips-stabilization.md`](frr-mips-stabilization.md),
  [`evpn-physical-erx.md`](evpn-physical-erx.md),
  [`evpn-kernel-capabilities.md`](evpn-kernel-capabilities.md).
