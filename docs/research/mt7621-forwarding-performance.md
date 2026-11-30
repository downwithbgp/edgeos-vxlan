# MT7621 forwarding-performance characterisation and hardware-acceleration boundaries

**Phase:** VII — physical ER-X forwarding performance
**Date:** 2026-11-29/30 UTC
**Branch:** `research/mt7621-forwarding-performance` (base `main` `179df585167baddafaa2bfaae075fc6012b9fbad`)
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), MediaTek MT7621, EdgeOS 3.0.1, Linux `4.14.54-UBNT`
**Status:** research record; measurements complete for the cases below; deferred cases are listed explicitly

## 1. Executive summary

The ER-X is a 2×MIPS 1004Kc/880 MHz, 253 MB device with one `mtk_soc_eth` GMAC, one
1024-descriptor DMA ring/NAPI, a five-port MT7530 switch and a live vendor HNAT. The most
important result is that the **production HNAT is active and offloads normal IPv4/IPv6
TCP/UDP flows in hardware, bypassing the Linux namespace dataplane**. The HNAT hairpins
same-port flows and can therefore make an experimental namespace path look like a fast
software path when it is not. All Phase 3 results were classified with the `mv7` counter
delta, the physical `eth1` delta, `itf0` drops, the ER-X CPU and captures.

* HNAT-eligible path: TCP 411–503 Mbps; large UDP (1024–1400 B) 0–11% loss up to ~355 Mbps;
  small/mid UDP (64–512 B) 44–80% loss at the high-rate points (51–71 kpps); ER-X CPU
  4–14% aggregate.
* Software path (ICMP, HNAT-ineligible): lossless 1.4–7.1 kpps at 10–51% CPU; the host
  `ping` generator, not the ER-X, is the limiter.
* Static VXLAN: TCP 183 Mbps (IPv6 underlay) / 214 Mbps (IPv4 underlay) against direct
  ER-X endpoint baselines of 558 / 510.6 Mbps; large UDP 50 Mbps at 0% loss; 64 B UDP
  endpoint-limited. The original 372 Mbps "IPv4" baseline was an IPv6 run and is withdrawn
  (§1.1, §8). The VXLAN encap/decap + bridge/veth path is CPU-only; no hardware VXLAN
  offload exists.
* The HNAT transit matrix shows zero `itf0`, `eth1` and `switch0.65` drop deltas; the
  earlier ~224k `itf0` rise occurred in the ER-X userspace endpoint diagnostic before the
  matrix (§1.1, §12). The point of the HNAT small-packet loss is not established.
* EVPN/multipoint/route-scaling performance was not re-measured with a fresh runtime;
  the exact Phase VI functional evidence and the static-VXLAN dataplane are recorded, and
  the re-measurement is a Phase VIII item.

### 1.1 Evidence corrections (2026-11-30)

An independent audit of the committed JSON/CSV evidence and the retained raw monitor logs
found two material corrections. The original evidence is preserved; the corrected runs
and the audit table are in
[`test/research/mt7621-performance/evidence/corrections/`](../../test/research/mt7621-performance/evidence/corrections/).

* **The original "IPv4 baseline" is IPv6.** All three `BASELINE-4-*` JSON files record
  `start.connecting_to.host = 2001:db8:7a::1`; `vxlan-static.sh` had hard-coded the IPv6
  endpoint and family 6 for both underlays. The helper is fixed. Corrected direct IPv4
  endpoint runs (2026-11-30T00:50Z): TCP 510.6/506.8 Mbps; UDP 1402 B 50.0/49.8 Mbps;
  UDP 64 B endpoint-limited. The 372 Mbps IPv4 comparison is withdrawn.
* **The ~224,646 `itf0` `rx_dropped` rise was not in the HNAT matrix.** It occurred in the
  ER-X userspace endpoint diagnostic at ~23:17–23:21, before the first matrix case. All
  37 HNAT transit rows show zero `itf0`, `eth1` and `switch0.65` drop deltas. The 64 B
  userspace-endpoint/VXLAN cases later added ~902k `itf0` drops, but the HNAT small-packet
  loss point is not established.
* The audit verified that all 34 UDP rows' iperf3 loss percentages match
  `lost_packets/sent_packets` within 0.05 percentage points; that every transit/VXLAN JSON
  remote host matches the declared target except the three mislabeled `BASELINE-4` rows;
  and that the original `SHA256SUMS` covers 54 files and verifies. CPU and rate
  conventions are in §6; the detailed record is in the corrections `README.md`.

## 2. Scope, evidence and authorization

The maintainer authorized physical ER-X access, read-only discovery, an off-device
configuration backup, isolated research namespaces/interfaces, bounded performance tests,
progressive load ramps, controlled saturation on the isolated path, packet capture of
research traffic and exact cleanup. No production route, firewall rule, interface address,
Route64 VXLAN, offload setting, affinity or kernel module was changed. The global
`hwnat` setting was not changed. Production addressing and raw firewall data are withheld;
experimental addressing is documentation-only.

Evidence classes: **H** physical ER-X, **N** Linux/ER-X namespace, **I** source-derived,
**A** off-device. A namespace or source result is not a hardware qualification.

## 3. Repository and hardware baseline

| Item | Value |
|---|---|
| Repository base | `179df585167baddafaa2bfaae075fc6012b9fbad` (`origin/main`, PR #18 merged) |
| Branch | `research/mt7621-forwarding-performance` |
| Off-device regression | `bash test/run.sh` — 376 checks (11 build + 64 helper + 122 firewall + 93 templates + 70 mock + 16 evidence) |
| Platform | EdgeRouter X `ER-e50`; MT7621 ver:1 eco:3; MIPS 1004Kc V2.15 |
| Firmware / kernel | EdgeOS 3.0.1 build 5862409 (2025-09-24); Linux `4.14.54-UBNT` `#1 SMP`, MIPS32r2 |
| CPU / RAM | 2 physical cores × 2 threads (4 logical CPUs), 880 MHz; 32K L1D + 32K L1I + 256K L2 per core; 253,192 kB RAM, no swap |
| Ports | eth0 WAN, eth1 host/hypervisor, eth4 production; eth2/eth3 no carrier (spare); all 1000/full where linked |
| Switch | MT7530 VLAN-aware switch; `switch0` CPU port and `switch0.<vid>` SVIs; no Linux bridge on the production path |
| Production config | `/config/config.boot` SHA-256 `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd`, 51,840 B; verified off-device |
| Production routing | 1 established IPv6 BGP session (2 prefixes); Route64 `vxlan41913`/table 41913/IPv6 rules intact; IPv4 policy rules none |
| Production firewall | normalized IPv4 `8a2d926…`, IPv6 `a792dff…`; 157/141 `-A` rules and 35 ipsets (identical to H0) |
| Recovery | key SSH + passwordless sudo verified; private `restore-runtime.sh`; serial console and backup router maintainer-provided, not exercised |

## 4. MT7621 platform architecture

**CPU/ISA.** `MediaTek MT7621 ver:1 eco:3`, `MIPS 1004Kc V2.15`, MIPS32r2 with
`mips16 dsp mt`. `CONFIG_MIPS_MT_SMP=y`, `CONFIG_SCHED_SMT=y`, `CONFIG_NR_CPUS=4`,
`CONFIG_PREEMPT_NONE=y`, `CONFIG_HZ_250=y`. The 880 MHz clock is in
`arch/mips/boot/dts/ralink/mt7621.dtsi:64` (`clock-frequency = <880000000>`) and the timer
in `arch/mips/ralink/timer-gic.c:23` (`mips_hpt_frequency = 880000000 / 2`). No cpufreq.
L1D/L1I 32K 4-way and L2 256K 8-way per core (sysfs). 253,192 kB RAM; no swap.

**Ethernet.** One `mtk_soc_eth` 0.1.2 GMAC at `1e100000.ethernet`; one RX and one TX DMA
ring of `NUM_DMA_DESC = BIT(10) = 1024` descriptors; one NAPI (`netif_napi_add`, weight 16;
`mtk_eth_soc.c:2090,2096`); one Ethernet interrupt line, all counts on CPU0 (246M+); `gsw`
also CPU0. RPS `0xe` (CPUs 1–3) on eth0/eth1/eth4/switch0/itf0; VLAN SVIs `0`; XPS `0`;
`rps_flow_cnt=0`. NET_RX softirq CPU0 358M vs ~37M on CPUs 1–3; `softnet_stat` shows
time_squeeze and small drop counts.

**Offloads.** `tx-checksum-ip-generic` on; TSO/GSO/GRO/SG on; `rx-checksumming` off
[fixed]; `tx-checksum-ipv4/ipv6` off [fixed]; `rx/tx-vlan-offload` off [fixed];
`tx-udp_tnl-segmentation`/`csum` off [fixed]; `rx-udp_tunnel-port-offload` off; LRO off;
`tx-lockless` on. The driver supports TX checksum, TSO, SG and VLAN insertion; it has no
RX checksum or UDP-tunnel/VXLAN offload.

**Switch.** MT7530 VLAN-aware switch, eth0–eth4 external ports, `switch0` CPU port and
`switch0.<vid>` SVIs; `bridge link` empty; the switch ASIC forwards L2 between ports.
Port VLANs in the production config: eth1 vids 65/405/8; eth4 vids 15/65/200/405/990.
The research path is on eth1/VLAN 65.

**Packet path (source-backed, confirmed where marked).**
host A macvlan → hypervisor virtio bridge → ER-X eth1 → MT7530 (VLAN 65) → CPU port →
`mtk_soc_eth` 1024-descriptor DMA → NAPI on CPU0 (H: interrupts; I: driver) →
RA_HW_NAT `ra_sw_nat_hook_rx` (I: `mtk_eth_soc.c:1107-1112`) →
`netif_receive_skb`/RPS to CPUs 1–3 → `switch0.65`/research netns → routing, Linux
bridge or VXLAN → TX DMA → `ra_sw_nat_hook_tx` (`mtk_eth_soc.c:976-983`) → CPU port →
MT7530 → host B. The switch ASIC can forward L2 between external ports without the CPU;
the router-on-a-stick path to/from the CPU is CPU-bound. The HNAT can bypass the CPU for
eligible IP flows after binding and can hairpin same-port flows.

## 5. Hardware acceleration (HNAT) and its boundary

The production config enables `system offload hwnat enable`; the live
`/proc/mt7621/hw_nat` is `1`; `show ubnt offload` reports "HWNAT offload module: loaded"
and IPSec offload loaded, DPI enabled. The implementation is the vendor Ralink/MediaTek
`net/nat/hw_nat` tree, enabled by the E50 defconfig:
`CONFIG_RA_HW_NAT=y`, `CONFIG_RA_HW_NAT_IPV6=y`, `CONFIG_RA_HW_NAT_TBL_16K=y`,
`CONFIG_RA_HW_NAT_BINDING_THRESHOLD=30`, TCP/UDP keepalive
(`arch/mips/configs/ubnt_er_e50_defconfig:379-382`). It implements IPv4 HNAPT/HNAT and
IPv6 1T/3T/5T/6RD route types (`net/nat/hw_nat/ra_nat.c`), with the
`ra_sw_nat_hook_rx/tx` hooks in the Ethernet driver.

The mainline `drivers/net/ethernet/mediatek/mtk_offload.c`/`nf_flow_table` path is a
different, IPv4-only implementation (`AF_INET6` returns `-EINVAL`) and is **not** the live
path: `CONFIG_NET_MEDIATEK_OFFLOAD` is absent from the retained `.config`, and no
`nf_flow_table`/`xt_FLOWOFFLOAD` module or FLOWOFFLOAD target is loaded. `ubnt_nf_app` is
a flow/DPI netfilter app (`nf_dpi` proc directory), not the HNAT engine.

**Observed boundary.** Normal TCP/UDP transit through the research namespace moved host
counters by gigabytes and `eth1` by ~233k packets while `mv7` saw only ~168 packets and
the ER-X CPU stayed ~10%; a host capture showed the ER-X `mv7` MAC hairpinning the flow
back out eth1. Normal ICMP floods moved `mv7` by ±10k packets and the ER-X CPU to ~30%
(software); IP-option ICMP floods behaved the same, so ICMP is a useful software-path
trigger. The FOE/HNAT table is not observable (no debugfs), so per-flow acceleration is
established by converging counter/capture/CPU/negative-control evidence, not by a global
enable bit.

**Capability matrix.**

| Capability | HNAT / hardware | Evidence |
|---|---|---|
| IPv4 routing/NAT | yes (HNAPT/HNAT) | source + observed bypass |
| IPv6 routing | yes (1T/3T/5T/6RD) in the vendor parser | source + the P02h bypass pattern |
| VLAN / switch L2 | hardware switch; HNAT VLAN IDs | source + switch config |
| Linux bridge | no HNAT; CPU | source; P03 did not validate |
| VXLAN over IPv4/IPv6 encap/decap | no; CPU only | source + VXLAN CPU/counters |
| Network namespace / veth / macvlan | no HNAT fast path; eligible IP flows can bypass the netns | observed `mv7`/`eth1` split |
| Firewall/CT | production firewall; HNAT separate | config + source |
| Checksum/segmentation | TX checksum/TSO/GSO/SG only; no RX checksum; no UDP-tunnel offload | `ethtool -k` |

## 6. Experimental topology, tooling and policy

The dev host is a virtio VM (20 vCPU Xeon E5-2630L v2; Linux 6.8.0-149). One host
interface, `enp1s0`, is connected to the ER-X eth1 on the production VLAN 65. The topology
was a shared-link router-on-a-stick:

* host A `p7a`: macvlan `mva7`, `198.51.100.2/24`, `2001:db8:7a::2/64`, default via the ER-X;
* host B `p7b`: macvlan `mvb7`, `203.0.113.2/24`, `2001:db8:7b::2/64`, default via the ER-X;
* ER-X research namespace `vxres7`: macvlan `mv7` on `switch0.65`, `198.51.100.1/32`,
  `203.0.113.1/32`, `2001:db8:7a::1/128`, `2001:db8:7b::1/128`, explicit /24 and /64
  routes, forwarding on, redirects off;
* static VXLAN: ER-X `vxe7` (VNI 5001) + `brv7` + `tn7`/`tn7p` tenant
  `2001:db8:50::2/64`; host `p7v` reference VTEP `mvv7`/`vxv7` + `brv7h` + `tnv7`/`tnv7p`
  tenant `2001:db8:50::1/64`; static FDB; MTU 1430 (IPv6 underlay) / 1450 (IPv4 underlay).

Documentation addressing only. The shared 1 GbE full-duplex link carries both directions;
the switch/HNAT can hairpin same-port flows. Path proof: A→B and B→A ping 0% loss for both
families; removing the ER-X /24 or /64 route gives 100% loss; restoring gives 0% loss;
the host `enp1s0` capture and the ER-X `eth1`/`mv7` counters distinguish the HNAT bypass.

**Tooling.** Host iperf3 3.16; ER-X iperf3 3.6. The host veth calibration gives TCP
12.1 Gbps one-flow / 40.4 Gbps four-flow and UDP 1.07 Gbps at 1400 B / 174 Mbps at 64 B, so
the host is not the 1 GbE link bottleneck. The **ER-X userspace iperf3 endpoint is
CPU-bound** (UDP 1400 B ~147 Mbps received at 97% CPU; UDP 64 B ~5.1 Mbps at 96% CPU; TCP
494–549 Mbps), so it is used only as a labelled endpoint and is present in both the VXLAN
and no-VXLAN baselines. The software-path generator is `ping -f`: ~2 kpps per process,
~7 kpps with four processes; it, not the ER-X, limits the software PPS table.

**Bounded policy.** 10 s default / 30 s maximum duration; 2 s warm-up; ≥10 s cooldown;
offered-load ramp 50/100/200/400 Mbps; stop on 3 consecutive management-ping losses, SSH
timeout >5 s, MemAvailable <40 MB, NAND/tmp free <20 MB, kernel OOM/error/call trace,
production BGP drop, or a production port error/drop delta >10. CPU >50% for 60 s is not
a stop condition during intentional tests. The shared production LAN means sustained
>500 Mbps or link saturation requires a maintainer-confirmed maintenance window; the
reported matrix stays at ≤400 Mbps offered. The sampler is a monitor, not hard containment
(no cgroup memory controller). Thermal is not observable.

**Packet-size convention.** Ethernet frame size **excluding FCS**; IPv4 `ping` data =
frame − 42, IPv6 `ping` data = frame − 62; UDP `iperf3 -l` is the UDP payload; the VXLAN
inner/outer sizes are stated separately.

**Rate and packet-rate convention.** TCP `bits_per_second` is application payload
goodput; UDP `bits_per_second` is the UDP payload rate, not IP or wire rate. A 1400 B
IPv4 UDP payload is a 1442 B Ethernet frame excluding FCS, or ~1466 B on the line with
FCS/preamble/IFG (~1.065× the payload rate). Offered PPS is
`sum_sent.packets / seconds`; received PPS is `sum_received.bytes / size / seconds`.
The ER-X userspace endpoint reports 0% loss even when its received rate is far below
offered, so the received rate/PPS is the usable figure for 64 B endpoint tests.

**CPU normalization.** `erx_cpu_pct` is the aggregate `/proc/stat` busy percentage over
the case window, `100 × (total − idle − iowait) / total`, summed over the four logical
CPUs; 100% means all four logical CPUs busy. `erx_cpu0_pct` is CPU0 only. The target is
two physical 1004Kc cores × two SMT threads; aggregate 25% is approximately one logical
CPU and aggregate 50% is approximately one physical core's two threads, not four
independent execution units. `host_cpu_pct`/`remote_cpu_pct` are iperf3 process/thread
CPU utilization, not normalized to a core count.

## 7. Native forwarding P01–P04

### 7.1 HNAT-eligible TCP/UDP (P01h/P02h)

The `mv7` delta is the namespace/software path; the `eth1` delta is the wire. The full
37-row matrix is in [`evidence/results.csv`](../../test/research/mt7621-performance/evidence/results.csv).

| Family | Case | Offered / received | Loss | `mv7` RX/TX | `eth1` RX/TX | ER-X CPU |
|---|---|---|---|---|---|---|
| IPv4 | TCP 1 flow fwd | 411 / 409 Mbps | — | 240/232 | 377k/382k | 11.3% |
| IPv4 | TCP 1 flow rev | 432 / 430 Mbps | — | 103/94 | 400k/401k | 11.4% |
| IPv4 | TCP 4 flows fwd | 476 / 468 Mbps | — | 532/525 | 445k/446k | 4.0% |
| IPv4 | TCP 4 flows rev | 503 / 493 Mbps | — | 303/297 | 466k/467k | 9.3% |
| IPv6 | TCP 1 flow fwd | 469 / 467 Mbps | — | 256/262 | 434k/434k | 10.2% |
| IPv6 | TCP 1 flow rev | 435 / 433 Mbps | — | 102/108 | 402k/402k | 5.1% |
| IPv6 | TCP 4 flows fwd | 480 / 471 Mbps | — | 520/526 | 451k/454k | 10.1% |
| IPv4 | UDP 64 B, 50 Mbps/1 flow | 26.2 / 7.7 Mbps | 69.7% | 142/134 | 519k/528k | 13.1% |
| IPv4 | UDP 64 B, 4×50 Mbps | 32.3 / 6.4 Mbps | 79.9% | 307/301 | 630k/632k | 4.5% |
| IPv4 | UDP 128 B, 50 Mbps/1 flow | 50.0 / 27.7 Mbps | 44.6% | 97/89 | 491k/498k | 11.6% |
| IPv4 | UDP 128 B, 4×50 Mbps | 62.0 / 12.2 Mbps | 79.9% | 214/208 | 608k/612k | 6.7% |
| IPv4 | UDP 256 B, 50 Mbps/1 flow | 50.0 / 46.6 Mbps | 6.7% | 68/62 | 246k/248k | 9.2% |
| IPv4 | UDP 256 B, 4×50 Mbps | 98.4 / 20.6 Mbps | 78.4% | 181/173 | 481k/481k | 10.9% |
| IPv4 | UDP 512 B, 50 Mbps/1 flow | 50.0 / 41.1 Mbps | 17.8% | 83/75 | 129k/137k | 13.6% |
| IPv4 | UDP 512 B, 4×50 Mbps | 200 / 45.8 Mbps | 76.8% | 195/187 | 490k/492k | 6.4% |
| IPv4 | UDP 1024 B, 50 Mbps/1 flow | 50.0 / 50.0 Mbps | 0% | 72/64 | 65k/71k | 11.2% |
| IPv4 | UDP 1024 B, 4×50 Mbps | 200 / 199 Mbps | 0.4% | 178/170 | 249k/253k | 8.1% |
| IPv4 | UDP 1024 B, 4×100 Mbps | 400 / 213 Mbps | 46.6% | 241/234 | 492k/496k | 10.3% |
| IPv4 | UDP 1400 B, 50 Mbps/1 flow | 50.0 / 50.0 Mbps | 0% | 72/64 | 46k/48k | 5.3% |
| IPv4 | UDP 1400 B, 4×50 Mbps | 200 / 200 Mbps | 0% | 173/166 | 183k/185k | 12.6% |
| IPv4 | UDP 1400 B, 4×100 Mbps | 400 / 355 Mbps | 11.3% | 223/215 | 360k/382k | 9.8% |
| IPv6 | UDP 64 B, 50 Mbps/1 flow | 21.5 / 6.2 Mbps | 70.7% | 131/137 | 420k/421k | 9.7% |
| IPv6 | UDP 256 B, 50 Mbps/1 flow | 47.9 / 14.7 Mbps | 68.4% | 86/89 | 240k/247k | 13.6% |
| IPv6 | UDP 1024 B, 200 Mbps/4 flows | 200 / 178 Mbps | 8.9% | 174/181 | 251k/… | 8.8% |
| IPv6 | UDP 1400 B, 400 Mbps/4 flows | 400 / 248 Mbps | 37.9% | 432/438 | 358k/… | 9.5% |

The pattern is clear: the HNAT path is efficient for large packets (up to ~355 Mbps at
1400 B, ~199 Mbps at 1024 B with four 50 Mbps flows) and poor for small/mid packets at
the actual offered rates (44–80% loss for 64–512 B). The ER-X CPU stays at 4–14%
aggregate, and `mv7` sees only tens-to-hundreds of packets, so the loss is not in the
Linux namespace stack. The transit monitor logs show zero `itf0`, `eth1` and
`switch0.65` drop deltas for every row in this matrix; the original `itf0` attribution
was the pre-matrix endpoint diagnostic (§1.1, §12). The point of the HNAT small-packet
loss is therefore not established in Phase VII-A. Phase VII-B B1 localized it to the
host/virtio receive path: at 64 B/40M the ER-X `eth1` RX/TX counters tracked the offered
~700k packets while the host `enp1s0`/`mvb7` received ~149k; the guest UDP socket errors
were ~2.7k and the ER-X drop/overflow/qdisc counters were zero. The "hardware-path
queue/port limitation" in §13/§14 is withdrawn; see `mt7621-forwarding-performance-b.md`.
Offered/received PPS examples: `P01h-udp64-50m`
51.2/15.0 kpps (69.7% loss); `P01h-udp512-50m` 12.2/10.0 kpps (17.8%); `P01h-udp1400-400m`
35.7/35.7 kpps (0%). The table's Mbps are UDP payload rates (§6).

### 7.2 Software path (P01s/P02s/P04)

Forced with ICMP floods (HNAT-ineligible), confirmed by `mv7` deltas matching the
packet count and by the ER-X CPU. Full rows in
[`evidence/software-icmp.csv`](../../test/research/mt7621-performance/evidence/software-icmp.csv).

| Family | Frame | Processes | TX/RX | Loss | Offered / received PPS | `mv7` RX/TX | ER-X CPU |
|---|---|---|---|---|---|---|---|
| IPv4 | 64 | 1 | 5000/5000 | 0% | 2002 / 2002 | 10008/10004 | 9.6% |
| IPv4 | 64 | 4 | 20000/20000 | 0% | 7087 / 7087 | 40004/40000 | 19.1% |
| IPv4 | 512 | 1 | 3000/3000 | 0% | 1750 / 1750 | 6004/6000 | 30.1% |
| IPv4 | 512 | 4 | 12000/12000 | 0% | 6253 / 6253 | 24008/24003 | 17.9% |
| IPv4 | 1400 | 1 | 2000/2000 | 0% | 1465 / 1465 | 4004/4000 | 17.0% |
| IPv4 | 1400 | 4 | 8000/8000 | 0% | 4708 / 4708 | 16005/16001 | 16.9% |
| IPv6 | 64 | 1 | 5000/5000 | 0% | 1791 / 1791 | 10007/10011 | 18.8% |
| IPv6 | 64 | 4 | 20000/20000 | 0% | 6428 / 6428 | 40008/40013 | 40.8% |
| IPv6 | 512 | 1 | 3000/3000 | 0% | 1740 / 1740 | 6008/6009 | 12.1% |
| IPv6 | 512 | 4 | 12000/12000 | 0% | 5769 / 5769 | 24005/24009 | 51.5% |
| IPv6 | 1400 | 1 | 2000/2000 | 0% | 1372 / 1372 | 4008/4011 | 38.6% |
| IPv6 | 1400 | 4 | 8000/8000 | 0% | 4866 / 4866 | 16007/16010 | 45.2% |

The software path is lossless at the tested rates; IPv6 is consistently more expensive
than IPv4 at the same packet rate. The `ping` generator is the limiter (~7 kpps with four
processes); the ER-X still has CPU headroom at 19–51%. P04 is this same namespace path
without VXLAN.

### 7.3 P03 software bridge

The namespace-local Linux bridge diagnostic (mv7 + veth to a second ER-X namespace) did
**not** forward: the bridge saw ingress (`mv7` RX ~77) but the veth RX stayed 0 and the
tenant ping was 100% loss in two setup variants. P03 is recorded as a **failed/limitation
case**, not a claimed bridge result; the cause is not established. The production switch
path is hardware L2 and is not a software-bridge comparison; a two-port hardware-switch
comparison is unavailable with one host link.

Phase VII-B B3 established the cause. The bridge membership, VLAN filtering and FDB are
correct: the second namespace -> `br7` ping is 0%, the `veth7p` MAC is learned on
`veth7`, and both `mv7`/`veth7` are VLAN 1 forwarding ports. But the external p7a
ingress/return through the `mv7` macvlan bridge port fails: the p7a ARP for the second
namespace resolves, the p7a ICMP is 100% loss, and the p7a research MAC never appears in
the `mv7` FDB. The P03 physical-ingress bridge is a macvlan bridge-port limitation in the
vendor 4.14 kernel; the veth-only bridge baseline is valid. See
`mt7621-forwarding-performance-b.md` §5.

## 8. Static VXLAN V01–V03

The ER-X research-namespace VTEP (`vxe7`, VNI 5001, static FDB) and the host reference
VTEP (`vxv7`) carried the tenant `2001:db8:50::1/::2`. The tenant ping was 0% loss in both
families. The no-VXLAN baseline uses the same ER-X userspace iperf3 endpoint on `mv7`; the
VXLAN path uses the ER-X tenant endpoint on `tn7p`. The endpoint cost is present in both
and the VXLAN delta is the encap/decap + bridge/veth path. Full rows in
[`evidence/vxlan-static.csv`](../../test/research/mt7621-performance/evidence/vxlan-static.csv)
and the baseline rows in `results.csv`.

| Case | Offered / received | Loss | `vxe7` RX/TX | `tn7` RX/TX | ER-X CPU |
|---|---|---|---|---|---|
| V02/V03 IPv6 underlay TCP 1 flow | 183 / 181 Mbps | — | 168148/21581 | 21581/168148 | 49.5% |
| V02/V03 IPv6 underlay UDP 64 B 50 Mbps | 34.6 / 4.0 Mbps | 0* | 240658/12 | 12/88511 | 66.3% |
| V02/V03 IPv6 underlay UDP 1382 B 50 Mbps | 50.0 / 49.8 Mbps | 0% | 45240/12 | 12/45240 | 16.0% |
| V01 IPv4 underlay TCP 1 flow | 214 / 212 Mbps | — | 193248/20440 | 20440/193248 | 52.4% |
| V01 IPv4 underlay UDP 64 B 50 Mbps | 31.1 / 3.4 Mbps | 0* | 236302/12 | 12/102039 | 63.7% |
| V01 IPv4 underlay UDP 1402 B 50 Mbps | 50.0 / 49.7 Mbps | 0% | 44594/12 | 12/44594 | 24.2% |
| Direct IPv6 endpoint baseline TCP 1 flow (no VXLAN) | 558 / 554 Mbps | — | — | — | 57.9% |
| Direct IPv6 endpoint baseline UDP 1382 B 50 Mbps | 50.0 / 49.8 Mbps | 0% | — | — | 13.6% |
| Direct IPv4 endpoint baseline TCP 1 flow (corrected) | 510.6 / 506.8 Mbps | — | — | — | 53.0% |
| Direct IPv4 endpoint baseline UDP 1402 B 50 Mbps (corrected) | 50.0 / 49.8 Mbps | 0% | — | — | 16.2% |

\*The userspace endpoint reports 0% loss even when its received rate is far below the
offered rate; the received rate is the usable figure for 64 B. The original `BASELINE-4-*`
rows were IPv6 (`2001:db8:7a::1`) and are not used; the corrected IPv4 runs are in
[`evidence/corrections/`](../../test/research/mt7621-performance/evidence/corrections/).

The VXLAN TCP path costs ~2.4–3× the direct endpoint path (183 vs 558 Mbps IPv6; 214 vs
510.6 Mbps IPv4). The `vxe7` and `tn7` counters show the outer/inner split and the
encap/decap per-packet work; the ER-X CPU rises to 16–66%. The IPv6 underlay's larger
outer header and lower inner MTU (1430 vs 1450) cost more than the IPv4 underlay. The
baselines are direct ER-X userspace endpoints, not matched tenant/transit paths; the
endpoint cost is present on both sides, and the V01/V06 delta includes the endpoint-family
difference. Matched comparisons are Phase VII-B work. No hardware VXLAN offload is
present. V02 and V03 use the same ER-X research namespace; V03 is the namespace-scoped
label. The 64 B VXLAN case is endpoint-limited and is not a forwarding ceiling.

## 9. EVPN-controlled forwarding (E01–E05)

The exact Phase VI MGMTd runtime was not re-staged in this session, so E01–E05 throughput
was **not re-measured**. The exact identities are retained: FRR 10.7.1 source `f8c0b08` +
the `mgmt_msg` patches `d9f798d7f`/`cf43a6285`, `--enable-vtysh --enable-mgmtd`, MIPS32r2
o32 FPXX, glibc max 2.19, 20.9 MB/86 entries
([`phase4-identities.txt`](evidence/frr-mips-stabilization/build/phase4-identities.txt)).
The Phase VI physical record establishes BGP EVPN type 2/3, two remote VTEPs, dynamic
FDB, individual VTEP withdrawal, endpoint relocation/FDB replacement, the 2 h continuous
run (234/234 probes), 24,314 KiB peak PSS and ≤1% steady-state CPU
([`frr-mips-stabilization.md`](frr-mips-stabilization.md) §11–12;
[`phase8-multipoint.md`](evidence/frr-mips-stabilization/physical/phase8-multipoint.md)).

The dataplane the EVPN FDB programs is the same kernel VXLAN/bridge path measured in §8:
FRR is a control plane and does not forward packets. A steady-state dataplane difference
between static VXLAN and EVPN-controlled VXLAN is therefore not expected; the measurable
EVPN-specific cost is control-plane CPU/memory and route/FDB programming, already bounded
by Phase VI. The matched E01–E05 throughput, the static-vs-EVPN comparison under identical
tenants/MTU/FDB semantics and the control-plane/dataplane contention test remain a Phase
VIII item. This is a limitation, not a claimed EVPN performance result.

## 10. Multipoint replication and latency

Phase 6 traffic measurements were not re-run. The Phase VI physical multipoint evidence is
retained: two remote VTEPs; BUM `ff02::1` as one VXLAN copy per reference (42 packets
each); unknown-unicast ARP and broadcast UDP on both; IPv4 known unicast 3/3; TCP/UDP over
the VNI; individual VTEP withdrawal (B 0/2 loss, A 3/3); restart recovery; MAC
relocation/FDB replacement with one missing response (~0.67%); 2 h resource/stability
(234/234 probes, 24,314 KiB PSS, 33,680 KiB RSS, min MemAvailable 79,004 KiB). The
aggregate-vs-tenant replication rate, per-destination delivery, the three/four-VTEP cost,
latency under progressive load, tail/jitter, congestion recovery and withdrawal under
load are unmeasured and are Phase VIII items.

## 11. CPU, interrupt, softirq and profiling boundary

The CPU topology is 2 physical 1004Kc cores × 2 threads at 880 MHz. The Ethernet
interrupt is entirely on CPU0 (246M+), as is `gsw`; RPS is `0xe` on the physical/VLAN
master interfaces, so protocol processing is spread to CPUs 1–3, but the NAPI/softirq
driver work remains on CPU0. NET_RX softirq is 358M on CPU0 vs ~37M on CPUs 1–3;
`softnet_stat` shows time_squeeze and small drop counts. The single 1024-descriptor ring
and single NAPI are fixed by the driver; the target has no RSS/ntuple/receive-hashing.

The `erx_cpu_pct` column in the CSVs is the aggregate busy percentage over the four
logical CPUs (`100 × (total − idle − iowait) / total`), not a per-core figure;
`erx_cpu0_pct` is CPU0. Because the two physical cores are SMT, a saturated physical core
appears as ~50% aggregate, and the report does not treat the four logical CPUs as four
independent execution units. The available evidence supports an interrupt/NAPI/CPU0
concentration hypothesis, not a proven bottleneck; per-CPU saturation and softirq
distribution are Phase VII-B B3 work.

Instrumentation available: `/proc/stat`, `/proc/interrupts`, `/proc/softirqs`,
`/proc/net/dev`, `/proc/net/softnet_stat`, `/proc/net/snmp`, `/proc/net/netstat`,
`/proc/slabinfo`, `/proc/mt7621/hw_nat`, `ethtool -S`, `ubnt-adk show-offload`, `dmesg`,
iptables counters, tcpdump. Unavailable: debugfs (`CONFIG_DEBUG_FS` absent), perf
(`CONFIG_PERF_EVENTS` absent, no `perf`), ftrace (`/sys/kernel/tracing` absent), kprobes,
conntrack proc, and the FOE/PPE table. Per-function profiling and a cycles-per-packet
figure are therefore **not** established; the software-path per-packet cost is reported
only as PPS vs CPU and the HNAT path as throughput vs CPU, with the HNAT/FOE state
unobservable.

## 12. Unresolved forwarding drops

The retained monitor logs place the `itf0` `rx_dropped` increase before the HNAT matrix,
not inside it:

| Window | `itf0` RX dropped | Delta |
|---|---|---|
| H0 baseline | 6,695 | — |
| ER-X userspace endpoint diagnostic (~23:17–23:21) | 231,341 | +224,646 |
| HNAT matrix (37 rows, 23:30–23:52) | 231,341 constant | 0 |
| Software ICMP/bridge (23:53–00:06) | 231,341 constant | 0 |
| 64 B endpoint/VXLAN cases (00:16–00:20) | 231,341 → 1,133,710 | +902,369 |

`itf0` is the `mtk_soc_eth` GMAC netdev; `rx_dropped` is incremented only in
`fe_poll_rx()` when `page_frag_alloc()` fails (`mtk_eth_soc.c:1045`), i.e. a CPU-path
RX-ring/page-pool signal. The HNAT transit matrix bypasses the CPU and shows zero
`itf0`/`eth1`/`switch0.65` drop deltas; the 64 B userspace-endpoint/VXLAN tests are
CPU-path and do increment `itf0`. The original statement that the HNAT small-packet loss
"is counted at the EdgeOS/switch `itf0` layer" is therefore withdrawn. The production
`vxlan900` had 8 `tx_carrier_errors` at H0 and `vxlan41913` had none; the Phase VI `vxe6`
had 20 aggregate TX drops. No new VXLAN drop was observed in the Phase 4 `vxe7`/`tn7`
counters; the 15/20 historical drops are not attributed to a flow or cause without
further evidence. The derived per-case table is
[`evidence/corrections/monitor-summary.csv`](../../test/research/mt7621-performance/evidence/corrections/monitor-summary.csv).

## 13. Preliminary performance model

* **HNAT-eligible large packets:** ~0.35–0.56 Gbps TCP and up to ~355 Mbps at 1400 B UDP
  with 4–14% ER-X CPU. The hardware path is not CPU-bound at these loads; the ceiling is
  the hardware/switch/queue path and the host link/receiver.
* **HNAT-eligible small packets:** 64–512 B UDP loses 44–80% at the actual offered rates
  while `mv7` sees only tens-to-hundreds of packets; the ER-X CPU is low. The transit
  matrix shows no `itf0`/`eth1`/`switch0.65` drops; Phase VII-B B1 localized the loss to
  the host/virtio receive path, not the ER-X HNAT/switch.
* **Software path:** ~1.4–7.1 kpps at 10–51% CPU in the ICMP tests; the `ping` generator
  is the limiter. The software path is not the production HNAT path; no cycles/packet is
  claimed.
* **VXLAN:** TCP 183/214 Mbps (IPv6/IPv4 underlay) vs 558/510.6 Mbps direct endpoint
  baselines; the encap/decap + bridge/veth per-packet cost and the ER-X userspace endpoint
  dominate. Large UDP at 50 Mbps is 0% loss; 64 B is endpoint-limited.
* **Namespace:** the HNAT can bypass the namespace for eligible TCP/UDP; ICMP/option
  traffic exercises the software path. The namespace traversal cost is visible only in
  the software-path CPU, not as a clean per-packet figure.

Uncertainty: the HNAT FOE state and queue counters are unobservable; the ER-X userspace
endpoint is in every VXLAN result; the host is a virtio VM; the link is shared; single
runs per cell; no cycles/packet measurement.

## 14. Ranked optimization opportunities

1. **HNAT small-packet loss path** — highest demonstrated relevance (44–80% loss for
   64–512 B UDP at the high-rate points, 51–71 kpps). The `itf0`/`eth1`/`switch0.65`
   transit counters are zero, so the first step is a progressive offered-load ramp with
   host-side and switch-side counters, not an `itf0` fix. Investigate the switch/HNAT
   queue/port mapping, `ethtool -S`, the `switch0` counters and the vendor driver before
   any change. High relevance, medium complexity, reversible, target-compatible; a
   controlled `hwnat`-disabled comparison needs separate authorization.
2. **NAPI/RPS/interrupt/backlog tuning** — CPU0 carries all Ethernet interrupts and NAPI;
   RPS already spreads protocol processing. Candidate: backlog/`softnet` tuning, queue
   distribution, or a vendor-compatible NAPI change. Medium relevance, low risk,
   reversible; target 4.14 limits modern threaded-NAPI options.
3. **VXLAN GSO/checksum/MTU/offload** — the VXLAN path has no UDP-tunnel segmentation or
   checksum offload; software GSO and the large per-packet cost are visible. Candidate:
   the vendor driver's GSO/checksum capabilities, a controlled kernel-backport
   assessment, and static MTU sizing (1430/1450). Medium-high relevance, medium-high
   complexity, target-sensitive.
4. **Static VXLAN/EVPN endpoint and topology** — the ER-X userspace endpoint dominates the
   absolute VXLAN numbers; a kernel-side endpoint or a matched external endpoint would
   isolate the encap/decap cost. Medium relevance, medium complexity, reversible.
5. **Control-plane/route generation** — the Phase VI per-route GoBGP CLI is a known
   controller bottleneck; a persistent gRPC/batched generator is low risk and directly
   addresses the route-scaling question.
6. **Multipoint replication/latency** — measure the aggregate-vs-tenant multiplication and
   latency under load for 2/3/4 VTEPs before considering HER or queue changes.
7. **Kernel backports** — only after the above establish a meaningful target limitation;
   the vendor 4.14 tree, the MIPS kernel module and the hardware qualification make this
   high complexity and high risk.
8. **MTU/PMTUD** — keep the documented static sizing (1430 IPv6 underlay, 1450 IPv4
   underlay) and the PMTUD findings; no dynamic-PMTUD dependency.

Phase VII-B B1 changes the priority for the current measurement rig: the ER-X forwards
the offered 64 B/40M load (`eth1` counters) while the host `enp1s0`/`mvb7` receives
~149k of 719k and the ER-X drop/overflow/qdisc counters are zero. The first optimization
target is the host receive/virtio path, not an ER-X HNAT queue change; the Phase VII-B
record will carry the final ranking.

## 15. Proposed Phase VIII experiments

1. Controlled HNAT-disabled comparison (`echo 0 > /proc/mt7621/hw_nat`, maintenance
   window, exact rollback) for IPv4/IPv6 TCP and large/small UDP, with the same `mv7`
   counter and capture controls.
2. HNAT small-packet loss investigation: progressive offered-load ramps with per-interface
   counters, `ethtool -S`, switch port counters, the HNAT port/queue mapping, the vendor
   driver, and a controlled port/VLAN comparison; no register writes. Treat `itf0` as a
   CPU-path endpoint signal, not the transit-loss location.
3. NAPI/RPS/interrupt/backlog experiment: CPU0/CPU1–3 distribution, `softnet_stat`,
   `netdev_max_backlog`, queue/port mapping and a vendor-compatible NAPI option.
4. VXLAN GSO/checksum/MTU/offload assessment: the driver's UDP-tunnel features, software
   GSO, the inner/outer MTU, and a controlled kernel-backport evaluation.
5. Exact Phase VI MGMTd runtime re-stage and E01–E05: one/two remote VTEPs, known
   unicast, concurrent flows, HER, bidirectional, and a matched static-VXLAN comparison.
6. Persistent GoBGP gRPC/batched route generator with wire-arrival timestamps, FDB
   completion and control-plane/dataplane contention at 10/100/1,000 routes.
7. Multipoint replication and latency: 2/3/4 VTEPs, aggregate-vs-tenant rate, tail/jitter,
   congestion recovery and VTEP withdrawal under load.
8. P03 software-bridge debug (veth/bridge/namespace) and a two-port hardware-switch
   comparison if a second host/port becomes available.
9. Target capture: physical-port/`switch0.65` capture to complement the reference-side
   outer-packet evidence.
10. Hardware qualification: the physical ER-X (H) for the cases above, thermal and
    long-duration stability, with the cgroup-memory limitation stated.

## 16. Cleanup and production-restoration verification

| Check | H0 | After cleanup |
|---|---|---|
| `/config/config.boot` SHA-256 / size | `92aaf640…c174cd` / 51,840 B | identical |
| BGP neighbors / Established | 2 / 1 | 2 / 1 |
| IPv6 BGP prefixes | 2 | 2 |
| Route64 rules / table 41913 / `vxlan41913` | 10410–10414 / default via `2a11:…::1` / up | identical |
| Firewall normalized IPv4 / IPv6 | `8a2d926…` / `a792dff…` | identical |
| Firewall `-A` rules / ipsets | 157 / 141 / 35 | 157 / 141 / 35 |
| ER-X network namespaces | 0 | 0 |
| Host research namespaces | none | none; `sadr-*` preserved |
| Host `enp1s0` production address | present | present |
| `crane.txt` | present, untracked | preserved |
| MemAvailable | 102,780 KiB | 128,256 KiB |
| Kernel OOM/call-trace/alignment scan | 0 | 0 |
| `vxlan900` / `vxlan41913` | 8 carrier errors / 0 | unchanged |

The experimental `vxres7`, `p7a`, `p7b`, `p7v`, `p7va`, `p7vb`, `vxres7b` and all monitor,
iperf3 and tcpdump processes were removed; the `mv7`/`mvv7`/`vxe7`/`vxv7`/`brv7`/`brv7h`/
`tn7`/`tnv7` interfaces are gone. Production routes, firewall rules, Route64 and the
persistent config were not overwritten. The firewall counters changed with the research
traffic; the counter-stripped rule sets are identical. Exact runtime firewall byte identity
was not re-established by a stored pre/post counter-stripped copy in this session beyond
the normalized hashes above; the limitation is retained.

Phase VII-B B0 re-established the baseline on 2026-11-30 (~00:45Z, label
`20261130T0100Z`): config and firewall hashes identical, 157/141 rules, 35 ipsets,
`MemTotal` 253,192 kB, `MemAvailable` 127,700 kB, conntrack 0, `hw_nat=1`, tenant ping
0% loss. The experimental `vxres7`/`p7a`/`p7b` topology was re-created for Phase VII-B;
this is recorded in `evidence/corrections/README.md` §6.

## 17. Repository state and regression

* Base `main`: `179df585167baddafaa2bfaae075fc6012b9fbad` (PR #18 merge).
* Branch: `research/mt7621-forwarding-performance`; the Phase VII-A record is commit
  `1baf4a2`. Phase VII-B adds the evidence corrections and later measurements on top;
  the final branch head is reported at the end of Phase VII-B.
* Baseline regression: `bash test/run.sh` — 376 checks (11 build + 64 helper + 122
  firewall + 93 templates + 70 mock + 16 evidence), all pass.
* Final validation: `bash test/run.sh`, `shellcheck` on the new helpers, `perl -c
  src/vyatta-vxlan-addr` and `git diff --check` are run before the commit; the result is
  recorded in the final report.
* `crane.txt` remains untracked and preserved; the unrelated `sadr-*` namespaces and
  `edgeos-ipv6-sadr` work are untouched.
* No release, tag, push, PR, FRR fork or upstream submission was created.

## 18. Limitations

* One host link to the ER-X; the A/B and VXLAN tenants share the production VLAN 65 and
  its 1 GbE port; the switch/HNAT can hairpin same-port flows.
* The dev host is a virtio VM; the physical link is visible only on the ER-X side.
* The production HNAT offloads eligible TCP/UDP; FOE/queue state is unobservable; only
  the ICMP/option path reliably exercises the Linux software path.
* The ER-X userspace iperf3 endpoint is CPU-bound and is present in every VXLAN result;
  the VXLAN-vs-native delta includes it. The VXLAN absolute numbers are endpoint-limited.
* The original `BASELINE-4-*` rows are IPv6 and are superseded by the corrected direct
  IPv4 endpoint runs; the 372 Mbps IPv4 comparison is not used.
* The HNAT small-packet loss point is not established; the transit matrix shows no
  `itf0`/`eth1`/`switch0.65` drops. The ~224k `itf0` rise was the userspace endpoint
  diagnostic, not the HNAT matrix.
* The corrected IPv4 baseline is a direct ER-X userspace endpoint, not a matched
  tenant/transit baseline; the V01 comparison includes the endpoint-family difference.
* P03 software bridge failed to forward; no software-bridge result is claimed.
* EVPN E01–E05 and multipoint replication/latency were not re-measured; the Phase VI
  functional evidence and the static-VXLAN dataplane are the basis.
* The route-scaling record uses a per-route GoBGP CLI; it is not intrinsic ER-X capacity.
* No debugfs/perf/ftrace/kprobes; no cycles/packet; no per-flow acceleration proof.
* Single runs per cell; no median/range; the `ping` generator limits the software PPS.
* The software-path PPS is a lower bound; the ER-X CPU still had headroom at 7 kpps.
* Target thermal and cgroup memory containment are unavailable; the sampler is not
  containment.
* The exact runtime firewall byte identity is a retained limitation; the normalized
  hashes and counts match.
* The small-packet loss is host/virtio-receiver-side (Phase VII-B B1); the Phase VII-A
  "hardware-path queue/port" framing is withdrawn. The host's hypervisor counters are
  unavailable; B2 must measure the receiver capacity.
* MAC Mobility sequence processing and PMTUD remain outside this performance record;
  the Phase VI/PMTUD limitations are unchanged.

## 19. Evidence and references

* [`evidence/results.csv`](../../test/research/mt7621-performance/evidence/results.csv)
  — 37 HNAT rows + 6 baseline rows (three `BASELINE-4-*` rows are mislabeled IPv6; see
  corrections); `software-icmp.csv` — 12 software rows; `software-bridge.csv` — 4 failed
  P03 rows; `vxlan-static.csv` — 6 VXLAN rows; the per-case JSON and a `SHA256SUMS`
  (54 files: 50 JSON + 4 CSV) are retained in the same directory. Raw monitor logs,
  `.err` files and ping/tcpdump output are retained privately off-device and are not part
  of the checksum set.
* [`evidence/corrections/`](../../test/research/mt7621-performance/evidence/corrections/)
  — corrected direct IPv4 baseline JSON/CSV, the `monitor-summary.csv` counter audit, and
  the detailed correction `README.md`.
* Helpers: `test/research/mt7621-performance/` (`topology.sh`, `monitor.sh`,
  `measure.sh`, `summarize-monitor.py`, `vxlan-static.sh`, `case-matrix.md`, `README.md`).
* Platform source: `arch/mips/boot/dts/ralink/mt7621.dtsi`,
  `arch/mips/ralink/timer-gic.c`, `arch/mips/configs/ubnt_er_e50_defconfig`,
  `drivers/net/ethernet/mediatek/mtk_eth_soc.[ch]`, `mtk_offload.c`, `mtk_offload.h`,
  `gsw_mt7621.c`, `mt7530.c`, `net/nat/hw_nat/ra_nat.c`, `fast_path.c`.
* Prior records: [`frr-mips-stabilization.md`](frr-mips-stabilization.md),
  [`evpn-physical-erx.md`](evpn-physical-erx.md), [`vxlan-pmtud.md`](vxlan-pmtud.md),
  [`evpn-kernel-capabilities.md`](evpn-kernel-capabilities.md),
  [`evpn-reference-fabric.md`](evpn-reference-fabric.md), and the
  `evidence/frr-mips-stabilization/` physical/build records.
