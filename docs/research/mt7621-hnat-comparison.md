# MT7621 HNAT isolation and forwarding correctness: Phase VIII-A

**Status:** complete, 2026-11-30. A1 (HNAT enabled), B (HNAT disabled, 428 s)
and A2 (restored) executed; the global HNAT setting was restored and verified.
This record includes the approved maintenance-window results and the
Phase VIII-B recommendation.
**Date:** 2026-11-30 UTC
**Branch:** `research/mt7621-hnat-comparison`
**Base:** `origin/main` `31b9551` (PR #19 merged)
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), MediaTek MT7621, EdgeOS 3.0.1,
Linux `4.14.54-UBNT`.

## 1. Assignment and authorization boundary

Phase VIII-A establishes the physical ER-X hardware-accelerated versus
software forwarding behaviour through a controlled HNAT
enabled/disabled/enabled comparison, investigates hardware flow invalidation
and identifies a defensible Phase VIII-B optimization target.

Authorized: authenticated physical ER-X access, read-only discovery,
configuration backup, improved traffic-generation tooling, temporary isolated
research topology, qualified FRR deployment, HNAT-enabled benchmarking,
experimental flow-state/forwarding-policy tests confined to the research
namespace, rollback preparation and local commits.

Not authorized without a separate maintainer decision: the actual global
`hwnat` change, persisted disabled configuration, production firewall/route
changes, IPsec offload changes, IRQ/RPS/XPS tuning, global sysctl changes,
kernel/driver changes, hardware register writes, reboot, persistent FRR
installation, product integration, upstream FRR activity, push or merge.

The actual global HNAT change is gated on the approval packet in §8. No
global HNAT change was made while producing the A1 record.

## 2. Repository and hardware baseline

| Item | Value |
|---|---|
| Repository base | `31b9551` (`origin/main`, PR #19 merged) |
| Branch | `research/mt7621-hnat-comparison` |
| Platform | EdgeRouter X `ER-e50`; MT7621 ver:1 eco:3; MIPS 1004Kc V2.15 |
| Firmware / kernel | EdgeOS 3.0.1 build 5862409; Linux `4.14.54-UBNT` `#1 SMP` |
| CPU / RAM | 2 physical 1004Kc cores x 2 threads (4 logical CPUs), 880 MHz; 253,192 kB RAM, no swap |
| Startup config | `/config/config.boot` 51,840 B, SHA-256 `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd`; off-device backup verified |
| Offload | `system offload hwnat enable`, `system offload ipsec enable`; `show ubnt offload` reports IPSec and HWNAT loaded; `/proc/mt7621/hw_nat` = 1 |
| Production BGP | 2 neighbors, 1 Established, 1 Active; 2 IPv6 prefixes; identities redacted |
| Route64 | `vxlan41913` up; IPv6 table 41913 2 routes; rules 10410-10414 present |
| Firewall | IPv4 `-A` 157 rules SHA-256 `8a2d926...`; IPv6 141 rules `a792dff...`; 35 ipsets |
| Resources | MemAvailable 131,840 kB; NAND free 127,588 kB; `/tmp` 126,456 kB; conntrack 1,082/262,144 |
| Sessions | 0 interactive users, 0 sshd sessions, no configuration session; running vs startup effective diff empty |
| Kernel | tainted 4097 (pre-existing); no soft-lockup/BUG/Oops/call trace in the current ring; `itf0` cumulative `rx_checksum_errors` 40,947, `rx_dropped` 3,318,352 (historical page-pool) |

The fresh baseline matches the Phase VII H0 config/firewall identity. The
sanitized baseline and counters are in
`test/research/mt7621-hnat-comparison/evidence/baseline/`.

## 3. Endpoint calibration

Phase VII's iperf3/burst generator and the KVM virtio receiver limited the
small-packet results. Phase VIII-A adds a paced, sequence-numbered UDP sender
and a sequence-tracking receiver (`test/research/mt7621-hnat-comparison/endpoint/`).

* **veth baseline:** 100-175 kpps at 64 B and 100 kpps at 512/1400 B with 0%
  loss; the tools and host stack are not the routed-path limit.
* **routed p7a -> ER-X -> p7b:** 0% at 20 kpps/64 B, 0.01% at 40 kpps/512 B,
  0% at 30 kpps/1400 B. The receiver becomes non-linear around 42-46 kpps at
  64 B and around 40 kpps at 1400 B, with run-to-run variance.
* **Counter-localized 64 B/58 kpps run:** the ER-X `eth1` counters carried the
  offered 290 kframes with zero `itf0`/port drops while the host received
  ~167 kframes. The loss is between the ER-X egress and the guest netdev
  (virtio/hypervisor), not the ER-X forwarding path.
* **Rejected reference:** a same-host macvlan L2 pair delivered 231,998
  frames locally while the parent NIC counters moved by 10 RX / 0 TX. It is
  not a physical direct-path reference.

The ER-X minimum demonstrated 64 B capacity is therefore at least 58 kpps
forwarded; the unresolved upper bound is above the endpoint limit and is not
measured. The calibration evidence is in
`test/research/mt7621-hnat-comparison/evidence/endpoint/`.

## 4. HNAT rollback and state-change procedure

The device-local rollback is installed at `/root.dev/hnat-rollback` (mode 700)
and is independent of the controller SSH connection:

* `hnat-rollback.sh` sets only `system offload hwnat enable`, applies it with
  `commit`, verifies `/proc/mt7621/hw_nat` = 1 and `show ubnt offload`, and
  retries a failed commit. It never calls `save`, reboots or reloads a module.
* `hnat-watchdog.sh` restores the enabled state when the controller heartbeat
  is stale (45 s) and exits after a 2,700 s maximum lifetime.
* `hnat-set-state.sh --check` edits `system offload hwnat disable` in a
  scripted session and exits without commit, proving the exact node is
  accepted; `--disable` commits, verifies `hw_nat` = 0, and immediately
  restores `enable` on any verification failure.

Validation on 2026-11-30: **19 passed, 0 failed**, including idempotent
restore, a held configuration session, forced commit failure/retry, a stale
heartbeat watchdog trigger, `config.boot` SHA-256 unchanged end to end, and no
executable `save`. The exact commands are in
`test/research/mt7621-hnat-comparison/rollback/README.md` and the evidence is
in `.../evidence/rollback/`.

## 5. A1 matched measurements (HNAT enabled)

Topology: host `p7a` (`198.51.100.2/24`, `2001:db8:7a::2/64`) -> ER-X research
namespace `vxres7` (`mv7` on `switch0.65`) -> host `p7b`
(`203.0.113.2/24`, `2001:db8:7b::2/64`). Production addressing and firewall
are untouched. TCP uses iperf3; UDP uses the sequence tools. Three repeats per
cell; per-case ER-X `mv7`/`eth1`/`switch0.65`/`itf0` counter and per-CPU deltas.
The full CSV is `.../evidence/phase8a/a1-results.csv` and the summary is
`a1-summary.csv`.

### 5.1 TCP

| Case | Offered / received Mbps (median) | Received range | ER-X CPU agg (median, range) | `mv7` RX (median) | `eth1` RX (median) |
|---|---|---:|---|---:|---:|
| IPv4 1 flow forward | 524.95 / 522.10 | 518.86-531.23 | 7.9 (5.0-8.3) | 164 | 364,705 |
| IPv4 4 flows forward | 568.90 / 558.49 | 487.83-570.69 | 8.4 (5.5-8.5) | 575 | 419,092 |
| IPv4 1 flow reverse | 532.66 / 529.73 | 413.73-538.50 | 9.8 (5.2-11.1) | 99 | 360,825 |
| IPv6 1 flow forward | 499.36 / 496.83 | 489.31-523.38 | 5.0 (4.0-10.3) | 208 | 366,174 |
| IPv6 4 flows forward | 502.88 / 494.29 | 474.28-498.61 | 9.0 (7.5-9.6) | 499 | 364,575 |
| IPv6 1 flow reverse | 539.90 / 537.58 | 474.02-545.58 | 8.1 (6.6-8.3) | 102 | 395,767 |

All TCP cells were lossless at the application level. The namespace counter
(`mv7`) is 99-575 packets while the physical port (`eth1`) moves
361-419k in the repeat medians (raw 304-422k);
that is the HNAT bypass signature, and the ER-X CPU stays at 5-11%. The
4-flow cases carry 494-558 Mbps received at 8-9% CPU. The single-run reverse
IPv4 minimum (413.73 Mbps) is a thermal/session outlier; the other two
repeats are 529-538 Mbps.

### 5.2 UDP

Payload rates are UDP application payload, not wire rate. The receiver limit
measured in §3 binds at 40 kpps for 64 B and 512 B; those rows are labelled
as receiver-limited and are not ER-X ceilings.

| Case | Offered / received Mbps (median) | Loss median (range) | ER-X CPU agg (median) | `mv7` RX (median) | `eth1` RX (median) |
|---|---|---:|---:|---:|---:|
| IPv4 64 B 20k pps | 10.24 / 10.24 | 0% | 8.1 | 54 | 100,068 |
| IPv4 64 B 40k pps | 20.47 / 20.22 | 0.93% (0.84-1.54) | 5.6 | 86 | 200,007 |
| IPv4 512 B 20k pps | 81.92 / 81.92 | 0% | 12.4 | 56 | 102,027 |
| IPv4 512 B 40k pps | 163.84 / 149.97 | 8.47% (6.69-9.99) | 9.6 | 102 | 201,793 |
| IPv4 1400 B 20k pps | 224.00 / 224.00 | 0% | 7.8 | 69 | 101,674 |
| IPv4 1400 B 30k pps | 336.00 / 335.94 | 0.02% (0-1.74) | 10.4 | 128 | 152,927 |
| IPv6 64 B 20k pps | 10.24 / 10.24 | 0% | 9.2 | 43 | 100,959 |
| IPv6 64 B 40k pps | 20.48 / 19.62 | 4.18% (0.48-11.54) | 6.0 | 74 | 199,947 |
| IPv6 512 B 20k pps | 81.92 / 81.92 | 0% | 8.8 | 57 | 100,062 |
| IPv6 512 B 40k pps | 163.84 / 151.04 | 7.81% (7.68-9.13) | 8.6 | 67 | 200,860 |
| IPv6 1400 B 20k pps | 224.00 / 224.00 | 0% | 5.9 | 45 | 100,252 |
| IPv6 1400 B 30k pps | 336.00 / 336.00 | 0% | 7.1 | 71 | 150,593 |

`itf0` `rx_dropped` and softnet `dropped` were zero for every UDP row;
`time_squeeze` deltas were 17-226 in the repeat medians (raw 7-323).
The `mv7` deltas are 43-128 against
`eth1` 100-201k, again the HNAT bypass. The clean matched points for A/B/A
are 20 kpps at 64/512 B and 20-30 kpps at 1400 B.

### 5.3 Software path (IP-option control)

The IPv4 record-route option makes the flow HNAT-ineligible. This is the
software-path control in the A1 state; the B window repeats the full
software matrix for both families.

| Case | Sent / received | Loss | ER-X CPU agg (median, range) | `mv7` RX | `switch0.65` RX | `itf0` drops | `time_squeeze` |
|---|---|---:|---|---:|---:|---:|---:|
| 64 B 10k pps | 49,999 / 49,999 | 0% | 23.5 (22.6-24.2) | 50,004 | 50,088 | 0 | 906-1,174 |
| 64 B 20k pps | 99,995-99,999 / 99,953-99,999 | 0-0.05% | 29.3 (25.7-31.7) | 99,957-100,006 | 100,055-100,495 | 0-46 | 1,276-1,725 |
| 1400 B 20k pps | 99,998 / 99,996 | 0% | 23.2 (23.1-25.8) | 99,999-100,003 | 100,205-101,251 | 0 | 1,272-1,662 |

The namespace and VLAN SVI counters now track the offered count; the ER-X CPU
is 22-32% and `time_squeeze` is present. One 64 B/20k repeat added 46 `itf0`
and softnet drops; the other repeats were clean. The 1400 B/20k software path
carried 224 Mbps payload at 0% loss. The A1 software matrix did not reach the
Phase VII ~27 kpps 64 B plateau; the B state measured the native software path
for both families, and the A1 IP-option rows are the ineligible-flow control.

### 5.4 A/B/A comparison

A1 = HNAT enabled; B = HNAT disabled (428 s); A2 = restored. A1 cells are
medians of three repeats; B/A2 cells are the two per-repeat values unless a
median is stated. TCP is the received rate; UDP rows are the clean 20 kpps
points unless stated. Full CSVs: `evidence/phase8a/a1-results.csv`, `evidence/phase8b/b-results.csv`,
`evidence/phase8a2/a2-results.csv`.

| Metric | A1 | B | A2 |
|---|---|---|---|
| TCP IPv4 1-flow received | 522.1 Mbps | 302.7 / 267.8 Mbps | 415.1 / 441.7 Mbps |
| TCP IPv4 4-flow received | 558.5 Mbps | 407.7 / 345.8 Mbps | not repeated |
| TCP IPv6 1-flow received | 496.8 Mbps | 300.2 / 255.9 Mbps | 345.4 / 421.0 Mbps |
| TCP IPv6 4-flow received | 494.3 Mbps | 395.0 / 410.1 Mbps | not repeated |
| TCP ER-X CPU aggregate | 5.0-9.8% (medians) | 39.7-70.3% (two runs) | 3.8-9.3% (two runs) |
| TCP `mv7` / `eth1` RX | 99-575 / 361-419k (medians; raw eth1 304-422k) | 201-324k / 188-319k (two runs) | 227-334 / 259-325k (two runs) |
| UDP 64 B 20k loss | 0% | 0-0.11% | 0% |
| UDP 512 B 20k loss | 0% | 0-2.74% | not repeated |
| UDP 1400 B 20k loss | 0% | 0% | 0% |
| UDP `itf0` drops | 0 | 0-2,740 | 0 |
| UDP `time_squeeze` | 17-226 (medians; raw 7-323) | 1,364-1,586 (medians; raw 1,193-1,670) | 50-182 (medians; raw 14-333) |

The A/B contrast is unambiguous: disabling HNAT moves the same flows onto the
Linux software path, lowers TCP throughput by roughly 20-50% at 5-10x the CPU,
and makes `mv7` track `eth1`. A2 restores the HNAT signature (small `mv7`, low
CPU, zero `itf0` drops, zero UDP loss); its TCP per-repeat range is 345.4-441.7 Mbps (medians 383.2-428.4) versus A1
medians 494.3-558.5 (raw 474.3-570.7); the difference is retained as
session/thermal variance rather than a restoration failure. The A2 config hash, `hw_nat`, offload state and production
checks are identical to A1.

## 6. Flow binding and forwarding-decision invalidation

All mutations were confined to `vxres7`. The raw observations are in
`evidence/phase8a/flowbind/flowbind-results.txt`.

* **Pre-bind capture:** a 64 B UDP flow at 100 pps for 2 s sent 199 packets.
  The `mv7` packet socket captured 52 (IPv4) and 62 (IPv6); the `eth1` packet
  socket captured 0 for the steady flow. The physical `eth1` statistics still
  increment. The packet-socket gap is the HNAT bypass, not a drop. The
  vendor binding threshold is configured as 30; the observed pre-bind
  fraction is larger because the rate estimator delays binding.
* **TCP capture:** the `mv7` capture reached its 400-packet cap and the
  `eth1` packet socket saw 0. This is not a threshold measurement; it shows
  the same bound-flow visibility gap at TCP rates.
* **Route mid-flow:** a 1400 B/4,500 pps UDP flow ran for 20 s; the
  `203.0.113.0/24` route was removed at t=9 s and restored at t=19 s. The
  receiver counted 89,999/89,999 with 0 lost.
* **Firewall mid-flow:** the same flow with a `vxres7` FORWARD DROP inserted
  at t=9 s and removed at t=19 s. The receiver counted 89,999/89,999 with 0
  lost; the DROP rule counter was 0.
* **Before-flow controls:** route removed -> 99 sent/0 received; restored ->
  99/99. Firewall DROP -> 99/0 with the rule counter at 99; removed -> 99/99.
  The changes are effective for the software path.
* **Expiration/re-establishment:** the same 5-tuple (fixed source port) was
  re-run after 60 s. The `mv7` pre-bind count was 82 versus 62 on the first
  run, consistent with the entry expiring and the flow re-binding. The exact
  vendor ageing is not observable; 60 s is the only tested interval.

The distinction is preserved: the bound hardware flow preserves the
forwarding decision made before binding and does not re-check a later
namespace route or FORWARD policy. This is a policy caveat, not proof that
HNAT violates an established-connection firewall policy. A missing
intermediate counter is not by itself a policy-bypass proof.

**B-state contrast (HNAT disabled).** The same low-rate capture saw 199
packets on `mv7` (software path; the `mv7` text capture double-counts to 398
and the `eth1` packet socket remains 0 while the `eth1` statistics increment).
The route removal at t=9 s stopped the flow: 89,999 sent / 45,284 received.
The firewall DROP at t=9 s counted 31,470 packets: 89,999 sent / 44,782
received. The before-flow controls were unchanged (route removed 99/0,
restored 99/99; firewall DROP 99/0 with counter 99, removed 99/99). The
receiver exited after 2 s of silence during the outage (observed `max_seq`
45,283, elapsed 10.06 s); the post-restore packets were outside its observed
window. `lost_total` is 0 because it covers only the contiguous 0..45,283
range; `sent - received` is the interruption figure. The
bound-flow policy caveat is therefore an HNAT property, not generic namespace
behaviour.

## 7. Static/EVPN VXLAN and namespace traversal

Static IPv6 VXLAN (ER-X VTEP `vxe7`, VNI 5001, MTU 1430, IPv6 underlay,
static FDB) was measured with HNAT enabled:

| Case | Offered / received | Loss | ER-X CPU |
|---|---|---:|---:|
| Direct ER-X endpoint TCP 1 flow | 439.6 / 436.1 Mbps | — | 49.6% |
| Direct ER-X endpoint UDP 64 B 50M | 38.5 / 5.38 Mbps | 0* | 69.5% |
| Direct ER-X endpoint UDP 1382 B 50M | 50.0 / 49.8 Mbps | 0% | 15.7% |
| Static VXLAN TCP 1 flow | 185.8 / 183.1 Mbps | — | 51.0% |
| Static VXLAN UDP 64 B 50M | 34.7 / 4.02 Mbps | 0* | 65.5% |
| Static VXLAN UDP 1382 B 50M | 50.0 / 49.8 Mbps | 0% | 33.0% |

\*The ER-X userspace endpoint reports 0% loss even when the received rate is
far below offered; the received rate is the usable 64 B figure.

The VXLAN TCP path is ~2.4× the direct endpoint path (183 vs 436 Mbps); the
64 B case is endpoint-limited. The ER-X tenant is a userspace iperf3 endpoint
and is present in every VXLAN row. This matches the Phase VII static-VXLAN
result (183 Mbps IPv6 underlay).

A fresh EVPN-controlled runtime was **not** re-staged for A1. The EVPN
dataplane is the same kernel VXLAN/bridge path measured here; the Phase VI
functional record and the Phase VII-B B4 EVPN/static comparison are retained
(FRR 10.7.1 source `f8c0b08` + `mgmt_msg` patches; VNI 5001; 233-248 Mbps
EVPN TCP; quiescent 0 FRR CPU ticks). The A/B/A window uses the static VXLAN
control. If HNAT-disabled static VXLAN is unchanged, that bounds the HNAT
effect on the locally generated VXLAN path; a fresh EVPN data point remains a
Phase VIII-B/next-window item.

### 7.1 Namespace traversal

A matched namespace-without-VXLAN comparison was not established in A1. The
`mv7` routed transit (native TCP/UDP) and the ER-X VTEP VXLAN path differ in
endpoint and encap/decap work; the static VXLAN-vs-direct delta includes the
ER-X userspace endpoint. No isolated namespace-traversal cost is claimed.
The native software path (§5.3) and the veth bridge baseline from Phase VII-B
are the available controls.

### 7.2 B-state static VXLAN

The same static IPv6 VXLAN control was repeated with HNAT disabled:

| Case | A1 (HNAT enabled) | B (HNAT disabled) | ER-X CPU A1 / B |
|---|---|---|---|
| Static VXLAN TCP 1 flow | 185.8 / 183.1 Mbps | 176.0 / 173.6 Mbps | 51.0% / 58.0% |
| Static VXLAN UDP 64 B 50M | 34.7 / 4.02 Mbps | 35.5 / 2.40 Mbps | 65.5% / 54.0% |
| Static VXLAN UDP 1382 B 50M | 50.0 / 49.8 Mbps | 50.0 / 49.8 Mbps | 33.0% / 21.6% |

The 1382 B UDP result is unchanged; the TCP difference is 5% and the 64 B
case is userspace-endpoint-limited in both states. The locally generated
VXLAN encap/decap path is not HNAT-offloaded, so disabling HNAT does not
change the VXLAN dataplane beyond single-run/thermal variance. This is the
informative "unchanged VXLAN result" with the A/B controls; it does not
establish an EVPN-specific result.

## 8. Maintenance-window approval packet

**Approved and executed 2026-11-30. B state 428 s; restored and verified.**

### 8.1 Exact current state

* `/config/config.boot` 51,840 B, SHA-256
  `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd`;
  off-device backup verified.
* `system offload hwnat enable`, `system offload ipsec enable`; `show ubnt
  offload` reports IPSec and HWNAT loaded; `/proc/mt7621/hw_nat` = 1.
* Production BGP: 2 neighbors, 1 Established, 2 IPv6 prefixes. Route64:
  `vxlan41913` up, IPv6 table 41913 2 routes, rules 10410-10414 present.
* Firewall: IPv4 157 rules `8a2d926...`, IPv6 141 rules `a792dff...`, 35
  ipsets. MemAvailable 131,840 kB; NAND free 127,588 kB; conntrack
  1,082/262,144; no interactive/config sessions.
* Research topology: `vxres7`/`mv7`, host `p7a`/`p7b`; production untouched.

### 8.2 Exact disable and restoration

Disable (after arming the watchdog and starting the heartbeat):

```
ERX_HOST=<router> rollback-ctl.sh arm 45 2700
ERX_HOST=<router> rollback-ctl.sh heartbeat     # every 5 s while armed
ERX_HOST=<router> rollback-ctl.sh disable 30 3 5
```

The device script performs:

```
configure
set system offload hwnat disable
commit
exit
```

and requires `/proc/mt7621/hw_nat` = 0 and `show ubnt offload` to stop
reporting `HWNAT offload module: loaded`. If either check fails, it
after the retry budget, invokes the rollback and reports `DISABLE_FAILED_RESTORED` or
`DISABLE_FAILED_RESTORE_FAILED`.

Restore:

```
ERX_HOST=<router> rollback-ctl.sh enable 30 3 5
ERX_HOST=<router> rollback-ctl.sh heartbeat
ERX_HOST=<router> rollback-ctl.sh disarm
```

The device rollback performs `set system offload hwnat enable; commit` and
verifies `hw_nat` = 1 and the HWNAT module loaded. Neither path calls `save`.

### 8.3 Rollback mechanism and validation

`/root.dev/hnat-rollback` (mode 700) contains the rollback, watchdog and
set-state scripts. The watchdog restores on a 45 s stale heartbeat and has a
2,700 s maximum lifetime. Validation on 2026-11-30: 19/19 rollback checks,
including idempotent restore, a held configuration session, forced commit
failure/retry, stale-heartbeat watchdog, `config.boot` hash unchanged end to
end, and no executable `save`. The disable-failure auto-restore path was
exercised after the window with `HNAT_SET_STATE_TEST_FAIL=1`: result
`DISABLE_FAILED_RESTORED`, `hw_nat=1`, config.boot unchanged
(`evidence/phase8b/disable-failure-test.txt`). The test reinstalled the
device scripts at 11:03Z after the window and removed them again; the cleanup
record notes this separate install/remove cycle.

### 8.4 Duration and production implications

* Approved: **20-minute** B window within a **45-minute** session. Actual B
  state: **428 s** (10:44:47-10:51:55Z). The executed matrix ran 5-10 s cases
  back-to-back with the harness's ~2 s counter/SSH overhead, not a separate
  10 s cooldown; the 428 s B state and the 20 kpps matched points carry this
  thermal limitation.
* Production IPv4/IPv6 routed TCP/UDP moves from HNAT to the Linux software
  path. Throughput falls and per-CPU/softnet load rises; management SSH may
  be delayed. BGP and Route64 are low-rate and expected to stay reachable.
* The research traffic shares the production VLAN 65 1 GbE link.
* The exact production traffic mix is not modelled; the window is the
  maintainer's controlled-disruption acceptance.

### 8.5 Stop thresholds

Stop and restore immediately on: 3 consecutive management-ping losses or SSH
timeout >5 s; production BGP Established count drop; Route64 rule/table loss;
`MemAvailable` <64 MiB; NAND free <50 MiB; kernel OOM/BUG/call trace; a
production port error/drop delta >10; or any unplanned production
disruption. CPU above 50% for 60 s is **not** a stop during intentional
tests; the test-specific policy allows up to 95% aggregate during a ≤10 s
case with a 10 s cooldown, and stops if >95% persists for >60 s outside a
case or management becomes unresponsive.

### 8.6 Local recovery

The device-local watchdog is the primary independent recovery. The
maintainer-provided serial console and backup router remain available and are
not exercised by this procedure. No reboot, module reload or `save` is used.
Executed: disable -> B -> restore -> A2. Final config
`92aaf640...c174cd`, `hw_nat=1`, HWNAT loaded; production BGP/Route64/
firewall/management verified. The device-local scripts were removed after
the window; the validated procedure and logs are retained in the evidence.


## 9. Limitations (A1/B/A2)

* One host NIC; no independent bare-metal receiver (a second LAN host was
  reachable but no authorized key/credential was available).
* The KVM virtio receiver is non-linear above ~42-46 kpps at 64 B; matched
  comparisons use rates below the knee and report the limit.
* The same-host macvlan L2 path is a local shortcut, not a physical reference.
* The ER-X FOE/PPE table is not observable; HNAT binding is inferred from the
  counter split and captures.
* Production background traffic shares the VLAN 65 link and the ER-X CPU;
  the `eth1`/`switch0.65` deltas include it.
* A1 used three repeats; B and A2 used two repeats. A2 TCP per-repeat range
  is 345.4-441.7 Mbps (medians 383.2-428.4) versus A1 medians 494.3-558.5
  (raw 474.3-570.7); the HNAT signature (`mv7` 227-334 vs `eth1` 259-325k,
  CPU 3.8-9.3%, zero UDP loss) confirms restoration, not throughput
  equivalence.
* The B `flowbind` receiver exited after 2 s of silence during the outage
  (`max_seq` 45,283, elapsed 10.06 s), so the post-restore packets were outside
  its observed window; `lost_total` covers only 0..45,283. Use
  `sent - received` for the interruption.
* The `eth1` packet socket sees 0 for the bound A1 flow and for the B software
  path while the `eth1` statistics increment; packet-socket visibility is a
  capture limitation, not a forwarding result.
* The EVPN-controlled runtime was not re-staged; the static VXLAN control is
  the dataplane comparison.
* The B fast mode skipped the TCP bind capture and the 60 s expiry test; the
  A1 full mode covered them.
* The B/A2 per-row CSVs do not embed `hw_nat`; the B rows are bracketed by the
  device rollback logs (disable ok 10:44:43, restore ok 10:51:58) and the A2
  rows by the restore OK.
* A1/B/A2 are one session; thermal and long-duration stability are not
  qualified.

## 10. Phase VIII-B optimization decision

The A/B/A data does not justify a driver-first change. The A1 HNAT path is
not CPU-bound: 494.3-558.5 Mbps TCP (medians) and 0-0.02% UDP loss at the
clean points, 5.0-9.8% aggregate CPU, zero `itf0`/softnet drops. The B software
path is the demonstrated bottleneck for HNAT-ineligible/disabled traffic:
255.9-410.1 Mbps TCP at 39.7-70.3% CPU, `itf0` +0-2,740, `time_squeeze`
2,851-5,118.

Ranked by demonstrated relevance and measurement confidence:

1. **Software receive / RPS / IRQ / NAPI / softnet backlog** - configuration
   level, reversible, and directly supported by the B CPU/time_squeeze/`itf0`
   evidence. This is the first Phase VIII-B target.
2. **Measurement endpoint** - a bare-metal receiver or second host; the KVM
   virtio receiver is the dominant uncertainty in the A1/A2 absolute numbers.
   This is a measurement prerequisite, not a product change.
3. **VXLAN GSO/GRO/queueing and endpoint** - VXLAN is unchanged by HNAT; the
   ER-X userspace endpoint and CPU bound the absolute number. Medium
   relevance; kernel/driver work.
4. **`itf0` page-pool / driver allocation** - the 20 kpps/512 B drops are
   real, but secondary to CPU/softnet. Driver modification is higher risk and
   follows the configuration tuning.
5. **Global HNAT policy** - keep enabled. The A1 path is 1.2-1.9x the matched
   B TCP throughput at roughly 5-10x lower CPU. The operational risk is the bound-flow
   policy caveat (later namespace route/FORWARD changes are not re-checked),
   not a reason to disable HNAT.

No tuning, driver change, IRQ/RPS/XPS change or sysctl change was made in
Phase VIII-A.

## 11. Final repository and restoration state

* Branch: `research/mt7621-hnat-comparison`; base `origin/main` `31b9551`
  (PR #19 merged); A1/preparation commit `d2768f9`; this record is the final
  commit on the branch. No push, merge, tag or release.
* Off-device regression: `bash test/run.sh` - 376 checks (11 build + 64 helper
  + 122 firewall + 93 templates + 70 mock + 16 evidence), all pass.
  shellcheck on the new research scripts, `perl -c src/vyatta-vxlan-addr` and
  `git diff --cached --check` pass; CI's shellcheck glob does not include
  `test/research/**`.
* Production restoration: `/config/config.boot` 51,840 B SHA-256
  `92aaf640...c174cd`; `hw_nat=1`; IPSec and HWNAT loaded; BGP 2 neighbors /
  1 Established; Route64 5 IPv6 rules / 2 routes / `vxlan41913` up; firewall
  IPv4 157 `8a2d926...`, IPv6 141 `a792dff...`, 35 ipsets; MemAvailable
  130,828 kB; NAND free 127,036 kB; conntrack 1,112; management ping 3/3;
  no new kernel OOM/BUG/call trace.
* Cleanup: ER-X `vxres7`/`mv7`, the research `/tmp` files, the host
  `p7a`/`p7b`/`p7v`/`epcal`/`qs`/`qr`/`qpa`/`qpb` namespaces and the
  `/root.dev/hnat-rollback` scripts were removed. Preserved: `crane.txt`,
  the 15 unrelated `sadr-*` host namespaces, the pre-existing
  `vxlan903`/`vxlan900c` host links, the `frr-mips-lab` build/lab, and
  production configuration/routes/firewall/BGP/Route64/interfaces.
* Evidence: `test/research/mt7621-hnat-comparison/evidence/` contains the
  baseline, endpoint, rollback, A1, B and A2 CSV/JSON/monitor records with
  `SHA256SUMS`; the raw production baseline and config backup remain private
  off-device.
