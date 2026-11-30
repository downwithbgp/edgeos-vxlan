# MT7621 software forwarding optimization: Phase VIII-B

**Status:** prepared 2026-11-30, **awaiting maintainer approval of the concrete
experiment and maintenance window**. No production-affecting runtime change has
been made. The read-only discovery and independent endpoint validation are
complete; the execution, measurement and restoration sections below are
placeholders until the window runs.
**Branch:** `research/mt7621-software-forwarding-optimization`
**Base:** `origin/main` `46b9fa2657afe24ce5e93527df409a9f4893fb4e` (PR #20 merge,
2026-11-30T06:36:22-05:00)
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), MediaTek MT7621, EdgeOS 3.0.1
build 5862409, Linux `4.14.54-UBNT`.

## 1. Assignment and authorization boundary

Phase VIII-B implements, measures and qualifies reversible runtime
optimizations for the physical ER-X, primarily for IPv6 VXLAN and BGP EVPN
forwarding. HNAT remains enabled; ordinary HNAT-accelerated routed traffic is
not the primary benchmark.

Authorized by the assignment: physical ER-X access, read-only discovery,
private experimental tooling, temporary experimental topology, qualified FRR
runtime, bounded forwarding measurements, temporary supported RPS,
receive-budget, backlog and queue-control changes, temporary supported Ethernet
IRQ-affinity changes, independent rollback, exact restoration, research
documentation and local commits.

Separate authorization is required for persistent adoption, global HNAT
changes, production routing/firewall changes, kernel/driver changes, module
replacement, firmware, hardware-register writes, clock/voltage changes, reboot,
product integration, push or merge. The concrete experiment and maintenance
window below require maintainer approval before any runtime mutation.

No tuning, IRQ/RPS/XPS or sysctl change was made while preparing this record.

## 2. Repository and hardware baseline

| Item | Value |
|---|---|
| Repository base | `origin/main` `46b9fa2` (PR #20 merge); branch created from this commit |
| Platform | ER-X `ER-e50`; MT7621 ver:1 eco:3; MIPS 1004Kc V2.15; 4 logical CPUs |
| Firmware / kernel | EdgeOS 3.0.1 build 5862409; Linux `4.14.54-UBNT` `#1 SMP` |
| CPU topology | cpu0/cpu1 = physical core 0 (threads 0-1); cpu2/cpu3 = physical core 1 (threads 2-3) |
| RAM | 253,192 kB, no swap |
| Startup config | `/config/config.boot` 51,840 B, SHA-256 `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd` |
| Running vs startup | Both effective states agree; the textual diff is only trailing comments/version lines |
| Offload | `system offload hwnat enable`, `system offload ipsec enable`; both modules loaded; `/proc/mt7621/hw_nat` = 1 |
| Production BGP | 3 Established sessions at capture |
| Route64 | `vxlan41913` up; policy rules and table 41913 populated |
| Firewall | IPv4 157 `-A` rules SHA-256 `8a2d926…`; IPv6 141 `a792dff…`; 35 ipsets |
| Resources | MemAvailable 131,132 kB; `/` 127,024 kB free; `/tmp` 126,428 kB free; conntrack 921/262,144 |
| Kernel | tainted 4097 (pre-existing); no OOM/BUG/call trace in the captured window |

The config/firewall identities match the Phase VIII-A baseline. The production
BGP Established count changed from the VIII-A capture (2 neighbors, 1
Established) to 3 Established; this is a production-state observation, not an
experimental change.

## 3. Read-only discovery

### 3.1 CPU, interrupt and softnet topology

* Four logical CPUs are two physical 1004Kc cores with two SMT threads each.
  CPU numbering does not imply independent execution units: aggregate CPU
  percentages must be read with that topology.
* IRQ 18 (`1e100000.ethernet`, the `mtk_soc_eth` line) carries 276M+
  interrupts, all on CPU0. IRQ 19 (`gsw`) is also CPU0-only; IRQ 20
  (`safenet-vdriver-eip93`) is present. `/proc/irq/18/smp_affinity` reads `f`,
  but `effective_affinity` reads `1` (CPU0).
* One Ethernet NAPI instance, one RX queue and one TX queue per interface.
  `ethtool -l`/`-c` are not supported; `ethtool -g itf0` reports RX 4096 / TX
  4096 (pre-set maximum 4095), and the qdisc is `pfifo_fast`.
* `/proc/softnet_stat` shows cumulative drops and `time_squeeze` on CPUs 1-3
  against CPU0; the current session has not yet separated historical from
  workload-correlated deltas.

### 3.2 Tuning-control inventory

| Control | Current value | Scope |
|---|---|---|
| `/sys/class/net/{eth0..eth4,itf0,switch0}/queues/rx-0/rps_cpus` | `e` (CPUs 1-3) | per-queue RPS |
| VLAN SVI `rps_cpus` (`switch0.65`, `switch0.15`, …) | `0` | per-queue RPS |
| `rps_flow_cnt` | `0` | per-queue RFS |
| `/sys/class/net/*/queues/tx-0/xps_cpus` | `0` | per-queue XPS |
| `net.core.rps_sock_flow_entries` | `0` | global RFS |
| `net.core.netdev_budget` | `300` | global softirq RX budget |
| `net.core.netdev_budget_usecs` | `2000` | global softirq time budget |
| `net.core.netdev_max_backlog` | `1000` | per-CPU backlog |
| `net.core.dev_weight` | `64` | per-NAPI poll weight |

All listed procfs/sysfs paths are root-writable. There is no `/proc/config.gz`
and no vendor kernel source tree in the repository, so the semantics are scoped
to the running `4.14.54-UBNT` interfaces rather than asserted from a modern
kernel. `netdev_budget`/`netdev_budget_usecs` are global `net_rx_action`
budgets; `dev_weight` is the individual NAPI poll weight and is inventoried
separately.

### 3.3 Endpoint calibration

The controller is a KVM guest (`virtio_net`, 20 vCPU, 90 GiB RAM) with one
virtio NIC (RX ring 256). A host-only veth calibration with the Phase VIII-A
paced sequence generator/receiver on 2026-11-30 produced 0% loss and:

| Payload | Offered | Received | Received PPS |
|---|---:|---:|---:|
| 64 B | 50,000 pps | 249,999 / 249,999 | 49,998 |
| 64 B | 100,000 pps | 499,996 / 499,996 | 100,008 |
| 64 B | 200,000 pps | 708,512 / 708,512 | 141,677 |
| 512 B | 50,000 pps | 249,999 / 249,999 | 49,995 |
| 512 B | 100,000 pps | 499,994 / 499,994 | 100,001 |
| 1400 B | 50,000 pps | 249,998 / 249,998 | 50,001 |
| 1400 B | 100,000 pps | 499,993 / 499,993 | 100,016 |

The sender/receiver are not the veth limit. The Phase VIII-A routed
calibration found the virtio receiver non-linear around 42-46 kpps at 64 B and
around 40 kpps at 1400 B. No bare-metal receiver is available; the previously
discovered second LAN host was not accessed. Absolute ER-X ceilings are
therefore not claimed; matched A/B/A comparisons below the endpoint knee are
the primary evidence.

## 4. Experiment topology and workloads

The Phase VII/VIII-A topology is reused; no new framework is built.

* host `p7a` (`198.51.100.2/24`, `2001:db8:7a::2/64`) and `p7b`
  (`203.0.113.2/24`, `2001:db8:7b::2/64`) on macvlans of the production LAN
  VLAN; default routes via the ER-X research namespace.
* ER-X research namespace `vxres7`: macvlan `mv7` on `switch0.65`,
  `198.51.100.1/32`, `203.0.113.1/32`, `2001:db8:7a::1/128`,
  `2001:db8:7b::1/128`, forwarding on, redirects/RA off.
* Static IPv6 VXLAN: ER-X `vxe7` (VNI 5001, MTU 1430) + `brv7` + tenant
  `tn7p` `2001:db8:50::2/64`; host `p7v` reference VTEP `mvv7`/`vxv7` + tenant
  `tnv7p` `2001:db8:50::1/64`; static FDB both sides.
* EVPN, only if a promising candidate exists: the qualified Phase VI corrected
  FRR 10.7.1 MGMTd-enabled runtime, VNI 5001, two remote forwarding VTEPs,
  head-end replication, individual VTEP withdrawal, and a bounded GoBGP API
  route-update workload.

Documentation addressing only. The shared 1 GbE link carries both directions;
the research topology shares the production VLAN 65 link and CPU, and the
counter deltas include background traffic. The ER-X tenant endpoint is a
userspace iperf3 endpoint and is present in every static-VXLAN row.

Principal workloads (10 s default, 3 repetitions where practical):

| ID | Workload |
|---|---|
| W1 | Static IPv6 VXLAN TCP 1 flow, host tenant → ER-X tenant (encap/decap + local endpoint) |
| W2 | Static IPv6 VXLAN TCP 1 flow, ER-X tenant → host tenant (reverse) |
| W3 | Static IPv6 VXLAN TCP 4 flows, host tenant → ER-X tenant |
| W4 | Static IPv6 VXLAN UDP 64 B, paced 50 Mbps |
| W5 | Static IPv6 VXLAN UDP 1382 B, paced 50 Mbps |
| W6 | Bidirectional W1 + W2 concurrently |
| W7 | Tenant ICMP latency under W1 or W5 load |
| W8 | Routed IPv4 UDP software-path control with IP record-route, 64 B/20k and 1400 B/20k |
| W9 | Routed HNAT control (IPv4 TCP 1 flow) to confirm the accelerated path is unchanged |

Frame/payload convention excludes FCS. A 64 B UDP payload becomes a 126 B
inner IPv6 Ethernet frame and a 196 B outer IPv6 VXLAN Ethernet frame; 1382 B
becomes 1444 B inner and 1514 B outer. UDP rates are application payload, not
wire rate. The ER-X userspace endpoint can report 0% loss while delivering far
below the offered rate, so received rate/PPS is the usable figure for 64 B.

## 5. Candidate matrix

One independent variable at a time. Every candidate is applied, read back,
measured, restored and verified before the next.

### 5.1 RPS

A path-localization pilot first determines which netdev's RPS applies to the
research traffic (`itf0`, `switch0`, `switch0.65`; `eth1` is the production
Local VLAN and is not assumed to carry the research VLAN). One diagnostic run
per netdev at `rps_cpus=0` against the W1 baseline identifies the effective
netdev. The candidate matrix is then applied to the verified path netdev(s):

| Candidate | Mask | Intent |
|---|---|---|
| R0 | `e` | baseline (CPUs 1-3) |
| R1 | `0` | RPS disabled diagnostic |
| R2 | `a` | one thread per physical core (CPU1 + CPU3), excludes IRQ CPU0 |
| R3 | `4` | other physical core only (CPU2), excludes IRQ CPU0 and its sibling |
| R4 | `f` | all logical CPUs, includes IRQ CPU0 |
| R5 | `6` | one thread per core (CPU1 + CPU2), alternative thread selection |

R5 is conditional on R2/R3 being ambiguous. Promising candidates receive the
full principal workload set and an interleaved A/B/A repetition.

### 5.2 Receive budgets

With baseline RPS: `netdev_budget` 600 and 1200 (usecs 2000);
`netdev_budget_usecs` 4000 and 8000 (budget 300); a combined candidate only if
the individual effects are beneficial. Measure delivered rate/PPS, loss,
`time_squeeze`, softnet drops, tail latency, CPU and management
responsiveness. A reduction in `time_squeeze` alone is not an optimization
result.

### 5.3 Backlog

`netdev_max_backlog` 2000 and 4000 with baseline RPS/budgets. Measure softnet
dropped, sustainable delivery, memory, queueing latency, tail latency and
recovery after congestion. A memory floor and immediate restore apply; a larger
queue is not accepted as capacity without delivered-traffic evidence.

### 5.4 Ethernet IRQ affinity

Conditional on the rollback validator proving that IRQ 18 can be written and
restored exactly (`smp_affinity` and `effective_affinity`). Candidates: CPU1
(mask `2`), CPU2 (mask `4`), CPU3 (mask `8`). Test with baseline RPS first;
interactions with the best RPS only after the independent effect is understood.
No claim of additional hardware receive queues.

### 5.5 RFS, XPS and queue controls

RFS is disabled (`rps_sock_flow_entries=0`, `rps_flow_cnt=0`). Transit
forwarding has no local receiving socket; the VXLAN outer socket is
kernel-owned, so RFS is not expected to affect the measured path. XPS has one
TX queue per interface (`xps_cpus=0`), so there is no multi-queue transmit
parallelism to exploit. `ethtool -l`/`-c` are unsupported. These are recorded
as dispositions, not tested as candidates. `dev_weight` is inventoried as the
per-NAPI poll weight and is not changed unless the global budgets show a
specific need.

## 6. Measurement validity and evidence

For every case: offered and received PPS/rate, loss, payload and frame sizes,
outer VXLAN size, pacing accuracy, sender/receiver capacity and endpoint CPU.
Per-logical-CPU utilization, IRQ deltas, NET_RX and NET_TX softirq deltas,
softnet processed/dropped/time_squeeze, `itf0` drop deltas, physical/research
interface and queue counters, MemAvailable/slab changes, FRR resource
consumption where applicable, actual sequence-numbered delivery and transit
latency. The historical 224,646 `itf0` drops are not reused as proof of transit
loss.

Three repetitions per important configuration; two where stated. Report
individual values, medians and ranges; do not select the highest isolated
result. Establish run-to-run variability with fresh interleaved A1/A2
baselines before attributing an improvement to tuning. The Phase VIII-A
A1/A2 TCP difference remains unexplained and is not assumed away.

## 7. Safety and independent rollback

Before any mutation, the controller installs `/root.dev/p8b-rollback` (mode
700) and writes an exact snapshot of every mutable value plus production
verification identities:

* all RPS, `rps_flow_cnt` and XPS queue values on every existing interface;
* `net.core.netdev_budget`, `netdev_budget_usecs`, `netdev_max_backlog`,
  `rps_sock_flow_entries`, `dev_weight`;
* IRQ 18 `smp_affinity`, `smp_affinity_list` and `effective_affinity`;
* `config.boot` SHA-256, `hw_nat`, HWNAT/IPsec module state, firewall
  `-A` hashes and ipset identity, BGP Established count, Route64 rule/table
  identity, `vxlan41913` state.

Restoration writes only sysfs/procfs from the snapshot, verifies every value
with a positive read-back, retries failures, and never enters the EdgeOS
configuration system, calls `commit`/`save`, reloads a module or reboots. The
device-local watchdog restores on a 60 s stale controller heartbeat and at an
absolute restoration deadline. The absolute deadline must fall inside the
approved window with time left for verification; the watchdog has no lifetime
beyond that deadline. A force-restore is available from the controller.

Stop and restore immediately for: management SSH/ping failure; unexpected
production BGP or Route64 degradation; kernel OOM/BUG/call trace; MemAvailable
< 60 MB; `/tmp` free < 20 MB; `/` free < 50 MB; unplanned production packet
loss or port error/drop delta > 10; loss of rollback capability; or an
unexpected persistent configuration change. Intentional short CPU saturation
is permitted. Workloads are bounded (10 s default, 30 s maximum, 2 s warm-up,
>= 10 s cooldown, <= 400 Mbps offered); memory and storage floors apply.

## 8. Proposed maintenance window

| Item | Proposed value |
|---|---|
| Window | 2026-11-30 13:00–16:00 UTC |
| Start / first step | install rollback, snapshot, validate rollback |
| Mutation hard stop | 15:10 UTC |
| Absolute restoration deadline | 15:20 UTC |
| Restoration verification | 15:20–15:50 UTC |
| Window end | 16:00 UTC |

The window and the absolute deadline are maintainer decisions. If a different
window is approved, the deadline is `window_start + 2 h 20 min` and must leave
at least 30 min for restoration verification before the window ends. The
watchdog deadline is the approved absolute deadline, not a longer implicit cap.
The experiment stops after the RPS/budget/backlog core if the window budget is
exhausted; IRQ affinity and EVPN confirmation are conditional and separately
recorded.

## 9. Results (pending window)

* Fresh interleaved A1/A2 baseline and run-to-run variability.
* RPS candidate results and the effective path netdev.
* Receive-budget and backlog candidate results.
* IRQ-affinity results, where supported and authorized.
* RFS/XPS disposition.
* Per-CPU and receive-processing findings.
* Static IPv6 VXLAN optimization results.
* Physical EVPN confirmation, where applicable.
* Combined candidate A/B/A results and bounded stability.
* Recommended runtime profile.
* Exact restoration verification and remaining bottlenecks.

## 10. Final decision (pending)

One of: (A) adopt a reproducibly beneficial runtime profile through a
separately authorized deployment; (B) retain the existing runtime configuration
because alternatives provide no sufficiently demonstrated benefit; (C) pursue
a specific targeted kernel or driver optimization because the measurements
establish a concrete bottleneck. Phase IX readiness is evaluated in all three
cases; open-ended performance research is not a prerequisite for product
integration.

## 11. Evidence and privacy

Raw production state remains private off-repository. The repository receives
sanitized measurements, rollback logs, hashes and checksums only. The
experimental helpers are under
`test/research/mt7621-software-forwarding-optimization/`. No production
addresses, prefixes, MACs, BGP peer/ASN identities, management addresses, keys
or tokens are committed. Unrelated `sadr-*` namespaces, `vxlan903`/`vxlan900c`,
`crane.txt` and the `frr-mips-lab` artifacts are preserved.
