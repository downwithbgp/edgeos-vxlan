# Phase VII-B B4: qualified EVPN runtime, matched forwarding, multipoint, latency and route generation

**Date:** 2026-11-30 UTC
**Branch:** `research/mt7621-forwarding-performance`
**Base:** `main` `179df585167baddafaa2bfaae075fc6012b9fbad`; B0 `aa91a0e`;
B1 `c18e81c`; B2 `bbf7888`; B3 `3ee8359`/`b6e5a9c`; B4 `39b46f2`; the later
B5 and final-review records follow.
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), EdgeOS 3.0.1, Linux
`4.14.54-UBNT`, MT7621.
**Research-only.** Documentation addressing only. No production
configuration, route, firewall, Route64, offload, affinity, sysctl or kernel
module was changed. The global HNAT comparison was not executed.

> **Final-review correction (2026-11-30, after `ad287d9`).** This B4 record is
> historical. The deployed payload is the stripped
> `minimal-mgmt-stabilized-stripped` archive (69 regular files + 17 symlinks =
> 86 files; 16 dirs; 102 tar entries; archive `128fb825…`), not the unstripped
> build artifacts listed in §1. The deployed stripped hashes and the
> build-vs-deployed reconciliation are in `runtime-identity.txt`; the
> 18,108 kB is four-daemon `VmRSS` at quiescence, not PSS, and is not
> comparable to the Phase VI 33,680 KiB three-PID sample or PSS 24,314 KiB.
> A/B are the two forwarding VTEPs; GoBGP is a control-plane route source
> (`flood: -`). The static/EVPN difference is single-run, not statistical or
> an intrinsic EVPN benefit; no precise absence of dataplane overhead is
> claimed. The 64/1400 B figures are UDP payloads; offered/received pps and
> target-side softnet/time_squeeze are in the final review; sender pacing and
> target pressure are both present, and no clean PPS ceiling is claimed. The
> retained HER pcaps have 20/21 outer frames; the earlier 40/42 was a
> derived-count discrepancy, not forwarding loss; the under-load A
> 0/35,711 result stands (`replication-analysis.txt`). The 8/75/702 ms are API
> prep+submit, not ER-X convergence; the route-target/first-poll/FDB method
> corrections are in the final review. The target has
> `tcpdump`/`tc`/`ethtool` but no function-level profiler. The original
> measurement files are unchanged.
> [Full final review](../../../../../../docs/research/mt7621-forwarding-performance-final-review.md).

## 1. Qualified runtime and topology

The corrected Phase VI MGMTd build was reused unchanged:

| Item | Identity |
|---|---|
| FRR | 10.7.1, source `f8c0b08` + patches `d9f798d7f`, `cf43a6285` |
| Binaries | zebra `2648f6cc…`, bgpd `27d87a56…`, mgmtd `eb1772f6…`, staticd `2bdd4a27…`, vtysh `afde8580…` |
| Libraries | `libfrr.so.0.0.0` `c86f4fdf…`, `libmgmt_be_nb.so.0.0.0` `06f5a2a7…` |
| Staging | `/root.dev/vxres-20261130/root`, 69-file SHA-256 manifest verified |

Topology:

```
host p7a (ref A) -- mva7 2001:db8:7a::2 --\
                                            ER-X vxres7 mv7 2001:db8:7a::1/128, 7b::1/128
host p7b (ref B) -- mvb7 2001:db8:7b::2 --/   bre7/vxe7 VNI 5001, tenant tne7-p 2001:db8:60::1/64
GoBGP 3.37.0 at 2001:db8:7a::14              ref tenants 2001:db8:60::2 / ::3
```

Verification: 3 BGP EVPN neighbors Established (A, B, GoBGP); VNI 5001 with
dynamic remote VTEPs/FDB; tenant ICMPv6 0% in both directions; no SIGBUS,
`NB_OP_CHANGE` or `BE-client` loop. Quiescent FRR sample over 21 s: 0 CPU
ticks in mgmtd/zebra/staticd/bgpd, aggregate RSS 18,108 kB, `MemAvailable`
107,692–107,848 kB, log directory 16 kB (see `static/quiescent-frr.txt`).

## 2. E01–E05 and the matched static control

Ten-second cases; per-case counters/monitor in this directory. CPU is the
ER-X device aggregate and the four logical CPUs; softnet is drop/time_squeeze
delta. The ER-X iperf3 endpoint is a userspace process and saturates one
logical CPU (`host_total` 92–99%); the device aggregate is therefore not an
endpoint-capacity figure.

| Case | Offered / received | Loss | ER-X CPU (CPU0/1/2/3) | Softnet drop/squeeze |
|---|---|---:|---|---|
| E01 TCP1 ER-X→A (one VTEP) | 233.76 / 233.65 Mbps | — | 42.8 (47.6/37.4/60.9/25.4) | 0 / 3,082 |
| E02 TCP1 ER-X→A | 232.00 / 231.87 Mbps | — | 40.3 (40.9/26.5/58.9/35.0) | 0 / 2,730 |
| E02 TCP1 ER-X→B | 247.78 / 247.64 Mbps | — | 41.2 (44.9/32.8/29.3/57.8) | 0 / 2,846 |
| E02 TCP4 ER-X→A | 230.20 / 229.89 Mbps | — | 44.8 (48.1/37.0/42.4/51.5) | 0 / 3,022 |
| E02 TCP1 A→ER-X | 206.00 / 202.95 Mbps | — | 52.6 (54.5/41.8/38.2/75.8) | 0 / 3,735 |
| E02 TCP1 B→ER-X | 209.36 / 206.13 Mbps | — | 54.3 (60.0/37.8/78.7/40.7) | 0 / 3,565 |
| E03 TCP1 concurrent ER-X→A+B | 161.82 + 154.04 Mbps | — | 54.9 (61.4/41.3/58.7/58.2) | 0 / 4,692 |
| E05 TCP1 bidirectional A | 144.27 + 146.67 Mbps | — | 67.5 (70.7/61.3/62.2/75.8) | 0 / 5,392 |
| E01 UDP1400 100M A→ER-X | 99.99 / 82.10 Mbps | 17.9% | 55.3 (57.8/31.3/78.5/53.6) | 21,283 / 3,681 |
| E01 UDP64 10M A→ER-X | 10.00 / 5.80 Mbps | 42.0% | 57.5 (74.8/74.6/44.0/36.6) | 11,255 / 4,854 |
| Static TCP1 ER-X→A | 209.01 / 208.84 Mbps | — | 41.5 (36.9/37.6/52.4/39.2) | 0 / 2,969 |
| Static TCP1 ER-X→B | 198.42 / 198.24 Mbps | — | 42.2 (38.9/50.6/43.0/36.3) | 0 / 2,959 |
| Static TCP1 A→ER-X | 188.18 / 185.56 Mbps | — | 54.3 (49.8/42.0/78.7/46.7) | 0 / 3,644 |
| Static UDP1400 100M A→ER-X | 99.99 / 72.17 Mbps | 27.8% | 46.1 (26.1/35.6/76.7/46.1) | 23,916 / 2,280 |
| Static UDP64 10M A→ER-X | 10.00 / 5.71 Mbps | 42.9% | 49.9 (43.3/39.4/73.2/43.7) | 7,944 / 2,694 |

The static control installed the same VNI/bridge/tenant and the equivalent
remote FDB entries manually, with FRR stopped. The EVPN TCP result is
10–20% higher than the static control; the difference is within the
session's single-run/thermal variance, and the static UDP row uses the
default iperf3 pacing while the EVPN pacing control below uses `--fq-rate`.
No isolated incremental control-plane cost is claimed; the quiescent sample
shows **0 FRR CPU ticks over 21 s**, which bounds any steady-state cost
below the sampler resolution, not to a hard zero.

## 3. Small-packet and offered-load behavior

The host iperf3 UDP sender is bursty. At 1400 B it offers 8.9/17.9/35.7 kpps
at 100/200/400 Mbps and the ER-X receives 7.0/2.5/2.0 kpps, with large
softnet drops and time_squeeze. Finer pacing reduces the loss:
`--fq-rate 100M` gives 88.14/99.99 Mbps (11.9% loss) versus 77.86 Mbps
(22.1%) without it. The 64 B ramp loses 35.9/73.3/89.3% at 10/20/40 Mbps.
The loss is therefore **pacing/queue limited**, not a clean forwarding
ceiling. TCP is ACK-paced: 4-flow A→ER-X reaches 294.26/285.98 Mbps with
98 softnet drops and 6,037 time_squeeze, the best EVPN software-path figure.
The ER-X userspace UDP sender is itself CPU-bound (46.9 Mbps at 1400 B,
2.86 Mbps at 64 B), so the ER-X→host UDP rows are endpoint-limited.

## 4. Multipoint replication and withdrawal

| Case | Outer VXLAN copies from the ER-X (20 BUM requests) |
|---|---|
| Two remote VTEPs | A=40, B=42 |
| One remote VTEP (B withdrawn) | A=42, B=0 |

The counts are observed outer copies, approximately two per request per
VTEP; the bridge multicast flood and the VXLAN all-zero entry mean the
count is not a clean one-copy-per-request metric.

Under controlled load (ER-X→A and ER-X→B UDP 20M/1400 B, 20 s; B bgpd
stopped at t=10 s), the A receiver log records **20.0 Mbps for 20 s, 0/35,711
lost (0%, 47.7 MB)**. The B receiver log falls to 0.00 bits/sec and the B
client control connection ends with `select failed`; the ER-X VNI during the
event shows A and the GoBGP VTEP only. Forwarding through the remaining A
VTEP was preserved; the withdrawn B VTEP's forwarding was removed. The
B-side per-flow loss is inferred from the VNI/FDB removal and the broken
control connection, not a clean client JSON.

## 5. Latency under load

Endpoint-to-endpoint ICMPv6 (A tenant → ER-X tenant), 50 packets at 20 ms;
RTT only, no one-way timestamp claim.

| Window | Loss | Median | p95 | p99 | Max |
|---|---:|---:|---:|---:|---:|
| Idle | 0% | 0.738 ms | 0.916 ms | 1.070 ms | 1.100 ms |
| 50 Mbps UDP load | 0% | 1.015 ms | 2.040 ms | 5.190 ms | 15.600 ms |
| 100 Mbps UDP load | 0% | 0.705 ms | 0.871 ms | 0.931 ms | 1.280 ms |
| After load | 0% | 0.950 ms | 1.140 ms | 1.710 ms | 2.090 ms |

The 100 Mbps UDP load is drop-heavy at the ER-X, so the ping path was not
congested in that case; the 50 Mbps row is the meaningful loaded tail.

## 6. Efficient EVPN route generation

A persistent GoBGP 3.37.0 API client (`routegen/`) adds EVPN type-2 MAC/IP
routes over one gRPC connection; the generator was validated against a local
GoBGP RIB without the ER-X (10 add/withdraw, local RIB 10/0, 8 ms). A single
type-3 IMET route for `2001:db8:7a::14` is added once so the remote VTEP has
a flood entry. The route target is **transitive** (`RT:65010:5001`); a
non-transitive RT (`UNK:64,2`) was rejected by the ER-X VNI and is the
documented fix.

| N | Prep | API submit | First poll | VNI MACs | EVPN RIB | FDB lines | Synthetic FDB | MemAvailable | BGP wire |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 10 | 4 ms | 8 ms | 1 s | 13 | 21 | 43 | 10 | 108,648 kB | 10 UPDATEs / 6.75 ms |
| 100 | 6 ms | 75 ms | 1 s | 103 | 111 | 313 | 100 | 108,556 kB | not captured |
| 1,000 | 34 ms | 702 ms | 1 s | 1,003 | 1,010 | 3,013 | 1,000 | 105,968 kB | not captured |

Withdrawals took 8/77/645 ms; the synthetic FDB returned to 0 each time.
The 1,000-route real-tenant pings were 3/3 to A and 3/3 to B, 0% loss. The
counts are different objects: VNI MACs include local/real/synthetic; the
EVPN RIB is the global best-route count; the FDB lines include self,
permanent and all-zero entries; "synthetic FDB" is the unique `dst
2001:db8:7a::14` entries. A bridge-master count was captured only at the
base (18 lines), not at peak. The first poll is a 1 s upper bound, not a
precise convergence time. The 100/1,000 wire UPDATE counts are not available
because the initial capture filter (`tcp port 1179`) missed the established
connection; the 10-route capture uses `tcp port 179 or 1179`.

## 7. Limitations

* Single runs; no median/range. The EVPN/static differences are not a
  controlled repeated measurement.
* The ER-X iperf3 userspace endpoint saturates one logical CPU; the host is a
  virtio VM with a shared 1 GbE link and a receiver limit around 32 kpps.
  The UDP results are pacing/endpoint limited, not a clean forwarding
  ceiling. The 64 B EVPN loss is not a clean small-packet capacity result.
* Two remote VTEPs only; the three/four-VTEP extension was not executed.
* The under-load B-side per-flow loss is inferred, not measured from a
  completed client JSON; the A receiver log is the forwarding-preservation
  evidence.
* The 100/1,000 synthetic BGP UPDATE wire counts were not captured; the
  API/VNI/FDB timings are the stage evidence. The synthetic routes have no
  real endpoints; the FDB/VNI completion is control-plane/kernel state and
  the real tenant ping is the forwarding-readiness check.
* The target has no `perf`, `oprofile`, `gdb`, `strace` or `valgrind`; it
  **does** have `/usr/sbin/tcpdump`, `/sbin/tc` and `/sbin/ethtool`; there is
  no function-level profiler. No kernel, driver, global HNAT, IRQ, RPS or
  sysctl change was made.
* The qualified runtime is research-only; the Phase VI containment caveat
  (no cgroup memory controller; monitoring plus watchdog) still applies.
* Privacy: all addresses are documentation prefixes; the evidence contains
  experimental MACs only. Production configuration, MACs and Route64 are not
  committed.

## 8. Evidence map

* `block1/` – E02/E03/E05 JSON, counters, monitor and `summary.csv`.
* `ramp/`, `ramp2/` – host-side UDP/TCP offered-load ramps and pacing control.
* `e01/` – one-VTEP cases and VNI state.
* `static/` – matched static-FDB cases and `quiescent-frr.txt`.
* `multipoint/` – HER copies, 1/2-VTEP states, under-load withdrawal logs.
* `latency/` – ping transcripts and `latency.csv`.
* `routes/` – 10/100/1,000 summaries, 1,000-route tenant ping, BGP capture
  and `wire-capture.txt`.
* `scripts/`, `routegen/` – session helpers (they require `ERX_HOST`; the
  hard-coded management address was removed) and the API generator; the
  vendor EdgeOS login banner was stripped from the text evidence.
* `runtime-identity.txt` – build versus deployed stripped hashes, file
  counts, daemon inventory, RSS basis and peer/VTEP relationship.
* `replication-analysis.txt` – retained HER capture counts and the 40/42
  derived-count discrepancy.
* [Phase VII final review](../../../../../../docs/research/mt7621-forwarding-performance-final-review.md)
  – consolidated findings and corrections.

`SHA256SUMS` covers every committed file in this directory.
