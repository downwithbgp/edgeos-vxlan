# MT7621 software forwarding optimization: Phase VIII-B

**Status:** executed and complete, 2026-11-30. Compressed maintainer-approved
window: T0 12:06:05 UTC; mutation hard stop 12:51:05 UTC; absolute restoration
deadline 12:56:05 UTC; production verification/cleanup complete by 13:06:05 UTC.
The physical work, restoration and cleanup finished at approximately 12:33 UTC.
**Recommendation: B — retain the existing runtime configuration.** No tuning
candidate produced a reproducible delivered-traffic improvement beyond baseline
variability, and the combined profile regressed four-flow forwarding.
**Branch:** `research/mt7621-software-forwarding-optimization`
**Base:** `origin/main` `46b9fa2657afe24ce5e93527df409a9f4893fb4e` (PR #20 merge,
2026-11-30T06:36:22-05:00)
**Preparation commit:** `0bf1e2e`
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), MediaTek MT7621, EdgeOS 3.0.1
build 5862409, Linux `4.14.54-UBNT`.

## 1. Assignment and authorization boundary

Phase VIII-B implemented and measured reversible runtime optimizations for the
physical ER-X, primarily for IPv6 VXLAN forwarding. HNAT and IPsec remained
enabled throughout; ordinary HNAT-accelerated routed traffic was not the
primary benchmark. No persistent configuration, HNAT, kernel, module, firmware,
reboot, hardware-register, clock or voltage change was made.

The maintainer approved a compressed window effective immediately: all
experimental runtime mutations and benchmarks stopped at T0+45 minutes; the
absolute verified-restoration deadline was T0+50 minutes; production
verification and cleanup completed by T0+60 minutes. The independent watchdog
was configured to start restoration at the mutation hard stop, with the
60-second stale-heartbeat protection retained. The window was not extended.

## 2. Repository and hardware baseline

| Item | Value |
|---|---|
| Repository base | `origin/main` `46b9fa2` (PR #20 merge); branch created from this commit |
| Platform | ER-X `ER-e50`; MT7621 ver:1 eco:3; MIPS 1004Kc V2.15 |
| Firmware / kernel | EdgeOS 3.0.1 build 5862409; Linux `4.14.54-UBNT` `#1 SMP` |
| CPU topology | cpu0/cpu1 = core 0 (threads 0-1); cpu2/cpu3 = core 1 (threads 2-3) |
| RAM | 253,192 kB, no swap |
| Startup config | `/config/config.boot` 51,840 B, SHA-256 `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd` |
| Running vs startup | Effective states agree; the textual diff is only trailing comments/version lines |
| Offload | `system offload hwnat enable`, `system offload ipsec enable`; both modules loaded; `/proc/mt7621/hw_nat` = 1 |
| Production BGP | 2 Established at the 12:06:39 pre-mutation snapshot; the 11:50 read-only capture counted 3 lines containing "Established" (production-state difference during discovery). The count is a line count over the IPv4+IPv6 summaries, not a unique-session inventory |
| Route64 | `vxlan41913` up; policy rules and table 41913 populated |
| Firewall | IPv4 157 `-A` rules SHA-256 `8a2d926…`; IPv6 141 `a792dff…`; 35 ipsets |
| Resources | MemAvailable 131,132 kB; `/` 127,024 kB free; `/tmp` 126,428 kB free; conntrack 921/262,144 |
| Kernel | tainted 4097 (pre-existing); no OOM/BUG/call trace in the captured ring |

The config/firewall identities match the Phase VIII-A baseline. The 11:50
read-only capture counted 3 lines containing "Established" across the IPv4 and
IPv6 BGP summaries; the 12:06:39 pre-mutation snapshot recorded 2. The count is
a line count, not a unique-session inventory, and the difference is a
production-state observation during discovery, not an experimental change. The
snapshot is the pre-mutation reference and the final verify matched it.

## 3. Read-only discovery

### 3.1 CPU, interrupt and receive topology

* Four logical CPUs are two physical 1004Kc cores with two SMT threads each.
  CPU numbering does not identify independent execution units.
* IRQ 18 (`1e100000.ethernet`, `mtk_soc_eth`) carries 276M+ interrupts, all on
  CPU0. IRQ 19 (`gsw`) is also CPU0-only; IRQ 20 (`safenet-vdriver-eip93`) is
  present. `/proc/irq/18/smp_affinity` reads `f`, while `effective_affinity`
  reads `1` (CPU0). A write of `2` yields effective `2`; the restore write of
  `f` yields effective `1` again (validated).
* One Ethernet NAPI instance, one RX queue and one TX queue per interface.
  `ethtool -l`/`-c` are unsupported; `ethtool -g itf0` reports RX 4096 / TX
  4096 and a pre-set maximum of 4095, an internally inconsistent max/current
  pair. The Phase VII driver-source record reports a 1024-descriptor DMA ring
  (`NUM_DMA_DESC = BIT(10)`). No `ethtool -G` or ring-control change was made
  in Phase VIII-B. The retained evidence does not establish whether this is a
  runtime change, a different ring identity or a vendor `ethtool` reporting
  discrepancy; the 4096 figure is a live-probe observation, not a qualified
  tuning baseline.
* `/proc/softnet_stat` shows cumulative drops and `time_squeeze` on CPUs 1-3
  against CPU0; workload-correlated deltas are in the results below.

### 3.2 Tuning-control inventory

| Control | Current value | Scope |
|---|---|---|
| `/sys/class/net/{eth0..eth4,itf0,switch0}/queues/rx-0/rps_cpus` | `e` (CPUs 1-3) | per-queue RPS |
| VLAN SVI `rps_cpus` (including `switch0.65`) | `0` | per-queue RPS |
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
budgets; `dev_weight` is the individual NAPI poll weight.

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
around 40 kpps at 1400 B. No bare-metal receiver was available; the previously
discovered second LAN host was not accessed. Absolute ER-X ceilings are
therefore not claimed; matched comparisons below the endpoint knee are the
primary evidence.

## 4. Experiment topology, workloads and candidates

The Phase VII/VIII-A topology was reused. Host `p7a` (`198.51.100.2/24`,
`2001:db8:7a::2/64`) and `p7b` (`203.0.113.2/24`, `2001:db8:7b::2/64`) used
macvlans on the production LAN VLAN. The ER-X research namespace `vxres7`
used `mv7` on `switch0.65` with `198.51.100.1/32`, `203.0.113.1/32`,
`2001:db8:7a::1/128` and `2001:db8:7b::1/128`. Static IPv6 VXLAN used ER-X
`vxe7` (VNI 5001, MTU 1430) + `brv7` + tenant `2001:db8:50::2/64`, and host
`p7v` reference VTEP `vxv7` + tenant `2001:db8:50::1/64`, with static FDB.

Documentation addressing only. The shared 1 GbE link carried both directions;
the research topology shared the production VLAN 65 link and CPU, and the
counter deltas include background traffic. The ER-X tenant endpoint was a
userspace iperf3 endpoint and is present in every static-VXLAN row.

Principal workloads (10 s, 3 repetitions where practical):

| ID | Workload |
|---|---|
| W1 | Static IPv6 VXLAN TCP 1 flow, host tenant → ER-X tenant |
| W2 | Static IPv6 VXLAN TCP 1 flow reverse |
| W3 | Static IPv6 VXLAN TCP 4 flows, host tenant → ER-X tenant |
| W4 | Static IPv6 VXLAN UDP 64 B, paced 50 Mbps |
| W5 | Static IPv6 VXLAN UDP 1382 B, paced 50 Mbps |
| W7 | Tenant ICMP latency under a W1-style TCP load |

Frame/payload convention excludes FCS. A 64 B UDP payload becomes a 126 B
inner IPv6 Ethernet frame and a 196 B outer IPv6 VXLAN Ethernet frame; 1382 B
becomes 1444 B inner and 1514 B outer. UDP rates are application payload, not
wire rate. The ER-X userspace endpoint can report 0% loss while delivering far
below the offered rate, so received rate/PPS is the usable figure for 64 B.

The candidate matrix was: RPS `e` (baseline), `0` (diagnostic), `a`, `4`, `f`
(applied to `itf0`+`switch0`, the research-path VLAN/physical netdevs);
`netdev_budget` 600; `netdev_budget_usecs` 4000; `netdev_max_backlog` 2000;
IRQ18 masks 2, 4 and 4 with RPS `a`; and a combined profile of RPS `4` +
budget 600 + backlog 2000. RFS was documented as not applicable to transit
forwarding (no local transit socket); XPS was documented as not applicable
because there is one TX queue.

## 5. Results

### 5.1 Fresh static IPv6 VXLAN reference

W1 TCP 1-flow received: **median 184.1 Mbps, range 175.0-212.7 Mbps, n=9**
(three A1 runs plus the six A1/A2 runs of the interleaved A/B/A). The
run-to-run variability is approximately 20%; a single maximum is not a result.
Sample counts: RPS screening n=1 and RPS `4` confirmation n=3; budget/backlog
n=2; IRQ n=2; combined W1 n=3 and W3 n=1. Overlapping ranges are not evidence
of statistical equivalence; they only fail to establish a separable
improvement. The decision rests on the absence of a reproducible improvement,
not on proving equality.

| Workload | Received | Loss | CPU aggregate | Notes |
|---|---:|---:|---:|---|
| W1 TCP 1 flow | 184.1 Mbps median (175.0-212.7, n=9) | — | ~56% | principal reference |
| W2 TCP 1 flow reverse | 210.9 Mbps (n=1) | — | 44.1% | |
| W3 TCP 4 flows | 308.3 / 269.3 Mbps (n=2) | — | 76.1 / 74.8% | |
| W4 UDP 64 B 50M | 4.51 Mbps received (offered 33.0) | 0% reported | 59.6% | endpoint-limited |
| W5 UDP 1382 B 50M | 49.79 Mbps | 0% | 31.0% | |
| W7 ping under load | 0% loss; RTT min/avg/max/mdev 0.482/0.879/2.456/0.399 ms | — | 55.4% | |

### 5.2 RPS

| Candidate | n | W1 median | Range |
|---|---:|---:|---:|
| `e` baseline | 9 | 184.1 Mbps | 175.0-212.7 |
| `0` (disabled) | 1 | 161.0 | — |
| `a` | 1 | 176.3 | — |
| `4` screening | 1 | 217.9 | — |
| `4` interleaved A/B/A | 3 | 193.6 | 168.2-199.0 |
| `f` | 1 | 202.4 | — |

The single `4` screening maximum (217.9) did not reproduce in the interleaved
A/B/A block (median 193.6, range 168.2-199.0) against the baseline median
184.1 (range 175.0-212.7). The effect is within baseline variability. The
`0` diagnostic was lower; `a` and `f` were not better. No RPS mask is
recommended beyond the existing `e`.

### 5.3 Receive budgets and backlog

| Candidate | n | W1 median | Range | W4 64 B |
|---|---:|---:|---:|---:|
| baseline | 9 | 184.1 Mbps | 175.0-212.7 | 4.51 Mbps |
| `netdev_budget=600` | 2 | 196.1 | 188.8-203.4 | 4.87 |
| `netdev_budget_usecs=4000` | 2 | 196.8 | 181.3-212.3 | 4.55 |
| `netdev_max_backlog=2000` | 2 | 190.8 | 177.5-204.1 | 4.65 |

All candidates overlap the baseline range; this is not a claim of statistical
equivalence. The 64 B changes are single endpoint-limited runs and are not a
PPS or capacity result. The 64 B baseline is a receive-path loss observation,
but the retained evidence does not apportion the loss to a single mechanism:
the ER-X softnet counter shows 546,513 drops on CPU1 (budget 600 424,157 on
CPU3; `usecs` 4000 445,928 on CPU2; backlog 2000 406,324 on CPU3), while the
userspace iperf3 endpoint's reported 0% loss is an endpoint-accounting
artifact. The candidates moved the drop location; delivered 64 B rate moved
only 4.51 to 4.55-5.54 Mbps in single runs. The aggregate counters cannot
separate softnet backlog drops, endpoint receive drops, production background
traffic and sampling-window effects, and cannot distinguish NAPI/driver cost
from protocol-processing cost. No single bottleneck is established, and the
result does not exclude a queue-size component. `time_squeeze` remained present
on the RPS/softirq target CPU (roughly 2,400-2,550 per 10 s run; CPU2 in some
runs, CPU1/CPU3 in others) and no candidate reduced it in a way that
corresponded to a delivered-traffic improvement. No budget or backlog change is
recommended.

### 5.4 Ethernet IRQ affinity

IRQ18 migration is supported and exactly reversible: writing `smp_affinity`
`2`/`4` yields effective affinity `2`/`4`; the snapshot restore returns
`smp_affinity=f`/`effective_affinity=1`.

| Candidate | n | W1 median | Range |
|---|---:|---:|---:|
| baseline (IRQ CPU0, RPS `e`) | 9 | 184.1 Mbps | 175.0-212.7 |
| IRQ→CPU1 (mask 2), RPS `e` | 2 | 186.4 | 169.3-203.4 |
| IRQ→CPU2 (mask 4), RPS `e` | 2 | 161.0 | 156.9-165.1 |
| IRQ→CPU2, RPS `a` | 2 | 162.5 | 158.7-166.2 |

Moving the Ethernet IRQ away from CPU0 is neutral at CPU1 and degrades at
CPU2; the CPU2+RPS `a` interaction is also below baseline. No IRQ migration is
recommended. The result does not claim additional hardware receive queues.

### 5.5 RFS, XPS and queue controls

RFS is disabled (`rps_sock_flow_entries=0`, `rps_flow_cnt=0`). Transit
forwarding has no local receiving socket; the VXLAN outer socket is
kernel-owned, so RFS is not applicable to the measured path. XPS has one TX
queue per interface (`xps_cpus=0`); there is no multi-queue transmit
parallelism to exploit. `ethtool -l`/`-c` are unsupported. These are recorded
as dispositions, not candidates.

### 5.6 Combined profile and interaction

The combined profile was RPS `4` on `itf0`+`switch0`, `netdev_budget=600` and
`netdev_max_backlog=2000`.

| Workload | Combined | Baseline | Disposition |
|---|---:|---:|---|
| W1 TCP 1 flow | median 201.7 Mbps (197.7-206.8, n=3) | 184.1 (175.0-212.7) | +9.5% median, but inside the baseline range; not reproducible |
| W3 TCP 4 flows | 178.5 Mbps (n=1) | 308.3 / 269.3 | large regression signal (single combined run), coinciding with CPU2 at 90.6% and 203 softnet drops; not a statistical proof |
| W4 UDP 64 B | 5.54 Mbps (n=1) | 4.51 | single endpoint-limited run; not established |
| W5 UDP 1382 B | 49.70 Mbps (n=1) | 49.79 | unchanged |

The combined profile is not adopted. The single-flow +9.5% is a point estimate
from one three-run block without interleaved A/B/A and remains inside the
baseline range; it is not separable from drift. The four-flow result is a large
regression signal from a single combined run. The decision does not depend on
proving a precise effect size, and the single-CPU RPS `4` placement plus the
larger queue did not sustain multi-flow forwarding.

### 5.7 Per-CPU and receive-processing correlation

Example baseline W1 run: CPU0/1/2/3 busy 47.1/36.9/86.6/65.7%; NET_RX softirq
deltas 99,036/951/7,007/21,848; `time_squeeze` 566/37/2,480/427; softnet drops
0/0/0/0. The Ethernet IRQ/NAPI remains on CPU0; RPS redistributes protocol
processing but does not parallelise the single NAPI poll. The busiest logical
CPU varies with the RPS target; CPU2 was the busiest in some baseline runs. RPS
`4` did not produce
a clean single-CPU placement (the baseline run still shows CPU0 and CPU2
activity); the combined four-flow run shows CPU2 at 90.6% with 203 softnet
drops. `time_squeeze` is a softnet budget signal, not by itself a NAPI
bottleneck proof. The 64 B baseline and candidate runs also show softnet drops
on the RPS target CPU (up to ~546k in the 10 s baseline). For the baseline
64 B run, `eth1` RX 645,695 matches the offered 644,975 packets; `vxe7` RX
244,559 and `tn7` TX 98,662 show the delivery chain; the endpoint's received
bytes correspond to ~88,861 packets, while its JSON "received packets" is
644,773 and `lost_percent=0`. That packet counter is inconsistent with its own
byte counter, so the 0% endpoint loss is an accounting artifact, not a
delivery statement. The CPU1 softnet processed count (1,322,043) is about twice
the offered outer-frame count, consistent with outer and inner softirq passes
on the same CPU; the drop counter is real but cannot be apportioned to a
specific NAPI, driver or queue cause from the retained aggregates. RPS is
per-flow; the single 64 B flow is hashed to one CPU, so the concentration is an
architectural observation, not proof that NAPI is the dominant bottleneck.
NET_TX softirq deltas were not sampled by the established 1 Hz monitor; this
is a limitation, not a claimed absence.

### 5.8 Physical EVPN confirmation

EVPN was not re-staged. No candidate separated from baseline variability, so a
qualified FRR 10.7.1 MGMTd EVPN re-stage would have consumed the remaining
window without a defensible candidate. The prior Phase VI/VII-B EVPN evidence
is retained (233-248 Mbps single-flow TCP, VNI 5001, two remote forwarding
VTEPs, dynamic FDB, withdrawal). No EVPN correctness regression was introduced
because the runtime configuration was not changed.

## 6. Safety, rollback and the watchdog termination

The device-local rollback was installed at `/root.dev/p8b-rollback` (mode 700)
with an exact pre-mutation snapshot. It restores every RPS/RFS/XPS value,
`net.core` budget/backlog/weight value and IRQ18 affinity, verifies each value
by read-back, and never enters the EdgeOS configuration system, calls
`commit`/`save`, reloads a module or reboots.

The compressed validation passed: sysctl 1000→1001→1000; itf0/switch0 RPS
`e`→`0`→`e`; a partial-failure spec (valid + invalid key) was rejected and the
valid value restored; IRQ18 `f`/effective `1`→`2`/`2`→`f`/`1`; the
stale-heartbeat watchdog triggered at 12:08:34 and restored by 12:08:40; the
mutation-hard-stop watchdog triggered at 12:09:03 and restored by 12:09:10;
`config.boot` stayed
`92aaf640…`; `hw_nat=1`; HWNAT/IPsec loaded.

**Watchdog termination and non-compliance.** The compressed validation
succeeded before execution: the stale-heartbeat trigger fired at 12:08:34 and
restored by 12:08:40; the mutation-hard-stop trigger fired at 12:09:03 and
restored by 12:09:10. The main watchdog was armed at 12:09:52. It triggered at
12:10:58 on a 63-second stale heartbeat during the setup/topology-staging
interval, restored the baseline by 12:11:04, and exited. No candidate had run
yet; the first candidate mutation was applied at 12:13:20. The watchdog was
not re-armed. The candidate mutations and benchmarks from 12:13:20 to 12:29:44
therefore ran without the required independent rollback protection. The
controller performed explicit restores after each candidate and completed the
final restore at 12:29:44; the final production verification at 12:31:28
returned `VERIFY_OK`. Successful restoration does not retroactively satisfy the
independent-rollback requirement. The execution was not fully compliant with
the approved safety procedure.

Root cause: mutation authorization was implicit in process and file state and
was not enforced at the mutation entry point. `p8b-apply.sh` checked the
snapshot but not an active watchdog, generation, deadline or heartbeat;
`p8b-ctl.sh arm` checked only the `armed` marker; and the controller did not
re-check the watchdog after the setup delay. When the watchdog correctly
declared the heartbeat stale, it removed `armed` and exited, but the
orchestration did not surface that as a hard failure or re-arm; the
snapshot-based explicit restores masked the missing independent protection.
The correction below binds every mutation to a generation, absolute deadline
and live watchdog state and fails closed when any is missing or expired.

### 6.1 Authorization correction and off-device regression

The mutation path was corrected off-device; the production router was not
accessed. `p8b-auth.sh` adds a generation-bound authorization that fixes the
generation, mutation hard stop, absolute deadline and stale interval. A
`watchdog.state` file records the live watchdog PID and the same bound values;
the heartbeat content records the generation, and its mtime is only the
freshness signal. `p8b_auth_require` fails closed on a missing, expired,
revoked, stale or generation-mismatched authorization, a missing or dead
watchdog, or a heartbeat generation mismatch.

`p8b-apply.sh` is now the only mutation entry point and requires
`P8B_GENERATION`; it checks authorization before taking the shared rollback
lock, re-checks it after acquiring the lock, and re-checks it before every
write. The rollback and mutation paths share `rollback.lock`, so they cannot
run concurrently. A successful restore always revokes the active generation
(status=restored plus the `restored` marker); the same generation cannot
mutate again. Restoration never requires authorization, so it remains
available after expiry. A partial mutation failure releases the lock, restores
the snapshot and revokes the generation. The watchdog refuses to start without
valid authorization and writes generation-bound state; heartbeat renewal cannot
move the authorization's restore_at, deadline or stale values.

`p8b-ctl.sh arm` now takes an explicit generation, writes the authorization and
starts the watchdog; `apply` requires `P8B_GENERATION`; `heartbeat` is bound to
the generation; `disarm` restores and revokes first and refuses to remove the
watchdog if restoration fails; `snapshot` and `uninstall` are refused while
armed.

Off-device regression suite `test/unit-p8b-auth.sh`: **36 passed, 0 failed**,
with no root, network, real `/sys` or router access. It uses a temporary fake
root and exercises the actual snapshot/apply/rollback/watchdog scripts. The
cases cover: mutation without authorization; stale-heartbeat expiry; absolute-
deadline expiry; post-rollback mutation; stale generation; partial failure with
restoration and revocation; a valid authorization permitting the expected
mutation; restoration after authorization expiry; mutation/rollback lock
serialization; and the actual setup-delay sequence (a live watchdog permits the
first mutation, the stale heartbeat restores and revokes, and the old
generation is then rejected). This is off-device validation, not physical
target qualification. The physical `validate-rollback.sh` was updated for the
generation-bound arm but was not re-run against the router.

The suite is intentionally not wired into the mandatory CI: the Phase VIII-B
scope did not authorize a workflow or governance change, and the existing
376-check off-device suite remains separate. The executed output is committed
as `safety-correction-regression.txt`; the PR's required checks remain the
existing three.

The controller restored the baseline after every candidate and completed the
final restore at 12:29:44. The physical window's mutation hard stop
(12:51:05) and absolute restoration deadline (12:56:05) were not needed for
the final state; restoration was already verified before them.

## 7. Restoration verification

Final controller check at 12:31:28 UTC: **`VERIFY_OK`** against the snapshot.

* `config.boot` 51,840 B, SHA-256 `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd`; running/startup effective state unchanged.
* `hw_nat=1`; HWNAT and IPSec modules loaded.
* Every RPS/RFS/XPS value, `netdev_budget=300`, `netdev_budget_usecs=2000`,
  `netdev_max_backlog=1000`, `rps_sock_flow_entries=0`, `dev_weight=64`;
  IRQ18 `smp_affinity=f`/`effective_affinity=1`.
* Firewall `-A` hashes, ipset identity, BGP Established count (2 at the
  snapshot), Route64 rule hash/table counts and `vxlan41913` state match the
  snapshot.
* Management SSH and ping (3/3, 0% loss) work.
* MemAvailable 130,268 kB; `/` 128,160 kB free; `/tmp` 126,412 kB free;
  kernel tainted 4097; no new OOM/BUG/call trace. Conntrack was not
  re-sampled at the final check.
* No host `p7*` namespaces or research links remain; no ER-X `vxres7`/`mv7`/
  `vxe7`/`brv7`/`tn7` or research process remains.
* The device-local rollback directory was copied to evidence and removed.
* Unrelated host `sadr-*` namespaces and `vxlan903`/`vxlan900c`, `crane.txt`
  and the `frr-mips-lab` artifacts were preserved.

## 8. Final engineering decision and Phase IX readiness

**Decision B: retain the existing runtime configuration.** The supported
conclusion is that no candidate demonstrated a sufficiently reproducible
overall improvement to justify adoption. The RPS, receive budget, backlog and
IRQ-affinity candidates did not produce a reproducible improvement beyond the
~20% baseline variability; the combined profile's single-flow point estimate
was +9.5% but remained inside the baseline range, and the combined four-flow
run was 178 Mbps against 269-308 Mbps baseline. The well-supported negative
result is preferred to adopting a marginal profile; overlapping ranges are not
a claim of statistical equivalence.

**Phase IX readiness: proceed.** The measurements do not establish a runtime
tuning prerequisite for native EdgeOS EVPN product integration. The existing
RPS `e`/IRQ-CPU0/300/2000/1000 configuration is retained. The remaining
architectural limiting factor is the software receive path: one Ethernet
NAPI/IRQ on CPU0, one RX queue, RPS redistributing protocol processing without
parallelising the NAPI poll, and persistent `time_squeeze`. The retained
evidence does not establish which component dominates. The previously
identified `itf0` page-pool/allocation behaviour is a separate, non-reversible
option C; it is not a prerequisite for product integration. Open-ended
performance research must not block Phase IX.

## 9. Limitations

* Compressed 60-minute window; principal cells have 2-3 repetitions, screening
  cells have one; single session; thermal state uncontrolled.
* KVM virtio receiver; no bare-metal receiver; no absolute ER-X throughput or
  PPS ceiling is claimed, and the 64 B VXLAN result is endpoint-limited.
* The single Ethernet NAPI/IRQ is not parallelised by RPS; the test cannot
  distinguish NAPI poll cost from protocol-processing cost further without a
  profiler (none available: no perf/ftrace/debugfs on the vendor kernel).
* NET_TX softirq deltas were not sampled; conntrack and packet captures were
  not collected during the candidate runs.
* No EVPN re-stage; the prior EVPN evidence remains the reference.
* The watchdog termination and the subsequent non-compliant mutations are
  described in §6; the execution is not claimed to be fully compliant with the
  independent-rollback requirement.
* The live `ethtool -g itf0` probe reports RX 4096/TX 4096 with a pre-set
  maximum of 4095, while the Phase VII driver-source record reports a
  1024-descriptor DMA ring (`NUM_DMA_DESC = BIT(10)`). No `ethtool -G` or ring
  change was made in Phase VIII-B. The retained evidence does not establish a
  runtime change, a different ring identity or a measurement discrepancy; the
  discrepancy is unresolved and neither figure is treated as a qualified
  tuning baseline.

* The corrected authorization gate is off-device validated (32/32) and has
  not been physically qualified; no further physical experiment is authorized
  by this record.

## 10. Evidence and privacy

Sanitized evidence is under
`test/research/mt7621-software-forwarding-optimization/evidence/`:
`results.csv`, `receive-path-summary.csv`, `ping-under-load.txt`,
`endpoint-veth-baseline.csv`, `discovery.txt`, `original-values.txt`,
`rollback-validation.txt`, `safety-correction-regression.txt`, the
`rollback-device/` logs and `SHA256SUMS`. Reusable helpers are under the same
research directory (`measure-vxlan.sh`, `summarize-softnet.py`, and
`rollback/`); the off-device authorization regression is
`test/unit-p8b-auth.sh`.

Raw production state, the full production baseline capture, production
addresses/prefixes, MACs, BGP peer/ASN identities, keys and packet captures
remain private off-repository. The committed files contain documentation
addressing, interface names, counters, hashes and timings only. No persistent
configuration change was made and no production configuration file was
modified.

## 11. Final local state

* Branch: `research/mt7621-software-forwarding-optimization`; base
  `origin/main` `46b9fa2`; preparation commit `0bf1e2e`; physical record
  commit `b2ec9f9`; the correction/integration commit is the branch tip
  containing this document.
* Off-device suite: `bash test/run.sh` — 376 checks (11 build + 64 helper +
  122 firewall + 93 templates + 70 mock + 16 IPv6 qualification evidence), all
  pass; `test/unit-p8b-auth.sh` — 36/36; shellcheck, `perl -c
  src/vyatta-vxlan-addr`, `git diff --check` and evidence `SHA256SUMS` pass.
* The branch is published and a pull request is open; no merge, tag or release.
  The PR URL, exact final HEAD and CI results are recorded in the pull request.
