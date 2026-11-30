# Phase VII-B B2 evidence: efficient generator and software forwarding ceiling

Status: 2026-11-30 UTC. Branch `research/mt7621-forwarding-performance`; B0
`aa91a0e`, B1 `c18e81c`; this B2 record is the next local commit. Research-only;
all addressing is documentation-only.

**Final-review correction (2026-11-30).** The ~27k pps 64 B figure is a
path-specific plateau on this receiver/`itf0` path, not a clean
device-independent software PPS ceiling. See the
[Phase VII final review](../../../../../../docs/research/mt7621-forwarding-performance-final-review.md);
the original measurement files are unchanged.

## 1. Generator

The host has no packaged `hping3`/`nping`/`tcpreplay`/`scapy`, but it has
`gcc` and `iperf3`. A small C generator, `../../../udpgen.c`, sends UDP with
`sendmmsg` and can set an IPv4 record-route option (`IP_OPTIONS`, 7 bytes).
The option makes the packet HNAT-ineligible in the vendor ER-X parser; the
no-option mode is the matched HNAT control. The generator is unconnected
(per-message destination), so the p7b's ICMP port-unreachable cannot abort it.
Build: `gcc -O2 -Wall -Wextra -o udpgen udpgen.c`.

Matched probe, 1,000 pps, 3 s, 64 B payload, 2,999 packets each:

| Mode | `mv7` RX/TX | `switch0.65` RX/TX | p7b `mvb7` RX |
|---|---|---|---|
| record-route option | +3,009 / +3,007 | +3,047 / +3,063 | +3,005 |
| no option (HNAT) | +43 / +41 | +581 / +593 | +3,004 |

The option mode traverses the ER-X research namespace; the no-option control
bypasses it. `probe-summary.txt` records the counts.

A `pktgen` 2.75 IPsec probe (5,000 packets, 128 B, 2,000 pps) was also run:
`mv7` +48, p7b +5,024, errors 0. The pktgen IPsec flag did not force the
software namespace and is not used; `pktgen-ipsec-probe.txt` records the
negative result. The pktgen module/device was removed after the probe.

## 2. Software-path ramp

10 s per case; the full table is `b2-summary.csv`; the generator rates are in
`gen-outputs.txt`. The first five `opt-*` cases lost their per-case ER-X
counter files and schedule rows during a transient SSH-collection failure;
their `switch0.65`/`itf0`/`eth1`/CPU/softnet values come from the continuous
1 Hz monitor (off-device) over the counter-file mtime windows. Their `mv7`
counters are missing; the later `opt-80k`, `opt-max` and `opt-1400` cases
retain `mv7` and confirm the software path (`b2-notes.txt`).

| Case | Offered pps | Software-processed pps | `itf0` RX dropped | CPU agg / CPU0 / CPU3 | p7b `mvb7` RX |
|---|---|---|---|---|---|
| opt-2k | 2,000 | 2,159 | 0 | 15.5 / 22.7 / 10.2 | n/a* |
| opt-5k | 5,000 | 5,028 | 0 | 23.2 / 25.2 / 42.0 | n/a* |
| opt-10k | 10,000 | 10,211 | 0 | 26.5 / 30.8 / 45.8 | n/a* |
| opt-20k | 19,992 | 20,050 | 0 | 39.5 / 54.9 / 71.7 | n/a* |
| opt-40k | 39,627 | 26,616 | 130,796 | 47.7 / 63.5 / 85.2 | n/a* |
| opt-80k | 67,541 | 27,057 | 405,369 | 46.9 / 70.9 / 82.6 | 139,866 |
| hnat-2k | 2,000 | mv7 +54 | 0 | 10.2 / 10.6 / 12.3 | 20,015 |
| hnat-10k | 9,995 | mv7 +21 | 0 | 8.8 / 9.0 / 8.3 | 99,964 |
| hnat-20k | 19,995 | mv7 +22 | 0 | 8.5 / 8.4 / 12.3 | 199,969 |
| hnat-40k | 39,497 | mv7 +22 | 0 | 13.5 / 9.0 / 16.5 | 319,162 |
| opt-1400-10k | 10,000 | mv7 +100,020 | 0 | 24.1 / 25.3 / 49.5 | 100,015 |
| opt-1400-20k | 19,981 | mv7 +199,810 | 0 | 33.7 / 38.5 / 65.4 | 199,806 |
| opt-max-64 | 54,132 | mv7 +138,192 | 132,597 | 45.0 / 64.8 / 76.4 | 64,526 |
| hnat-max-64 | 58,244 | mv7 +71 | 0 | 16.8 / 19.1 / 21.3 | 73,791 |

\*The host `mvb7` counter was not retained for the five early cases; the later
HNAT controls provide the receiver measurement.

The software path plateaus at about **27k pps for 64 B** (`switch0.65` 26.6k
at 39.6k offered, 27.1k at 67.5k, 27.7k at the 54k max case) while `itf0`
`rx_dropped` grows by 13.1k pps at 40k offered and 40.5k pps at 67.5k. The sum
of processed and dropped packets matches the generator count (e.g. 270,566 +
405,369 = 675,935 vs 675,449 sent). The `itf0` drop is the `page_frag_alloc`
failure in `fe_poll_rx()` (`mtk_eth_soc.c:1045`), i.e. the CPU-path RX
ring/page-pool limit, not the HNAT/switch. The softnet `dropped` counter
matches the `itf0` `rx_dropped`; `time_squeeze` is 3,913 at opt-40k and 4,381
at opt-80k. CPU0 and CPU3 carry the software path (CPU3 85.2% at opt-40k,
82.6% at opt-80k); the aggregate 47% hides the per-logical-CPU saturation.

At 1400 B the software path handles 10k and 20k pps with zero `itf0` drops
and `mv7` = generator count (100,020 and 199,810); the 20k case is 33.7%
aggregate CPU. The 64 B path plateau is page-pool/softnet-limited in this
run; it is a path-specific plateau, not a clean device-independent PPS
ceiling.

The HNAT controls (`hnat-*`) show `mv7` +21-54, zero `itf0` drops, and
8-17% CPU; the HNAT path forwards 58,244 pps at the ER-X without `itf0`
drops. The p7b `mvb7` RX is 20,015/99,964/199,969/319,162 at 2k/10k/20k/40k
and 73,791 at the 58k max case: the receiver is ~32k pps at 40k offered,
non-linear at 58k. The host `enp1s0` `rx_queue_0_drops` is 0; the missing
frames are before the guest netdev (virtual link/hypervisor/virtio), as in B1.

## 3. Capacity summary

* Generator: 58,244 pps max (5 s, 64 B, no option); 54,132 pps max with the
  option; the 80k target produced 67,541 pps. The host `enp1s0` TX counters
  and `tx_queue_0_packets` follow the generator; the qdisc dropped 0;
  `enp1s0` has no TX checksum/TSO/GSO and one 256-entry virtio queue.
* Receiver: ~32k pps at 64 B (hnat-40k); 73,791 in 5 s (14.8k pps) at the
  58k max offered; zero `enp1s0` `rx_queue_0_drops`; the loss is before the
  guest netdev.
* Software ER-X path: ~27k pps at 64 B, limited by the `itf0` RX page
  pool/softnet drops; 20k pps at 1400 B is clean. The HNAT ER-X path handles
  58k pps with zero `itf0` drops.
* The current measurement host cannot receive above ~32k pps at 64 B; the
  measured 64 B path plateau (~27k) is below that, but it is path-specific
  and limited by the `itf0` page pool/softnet and the receiver, not a clean
  device-independent software PPS ceiling. The 1400 B path is at least 20k
  pps and is receiver/generator-limited in this run.

## 4. Limitations

* Five early `opt-*` cases lack per-case `mv7`/host counters; the continuous
  monitor supplies the ER-X `switch0.65`/`itf0`/CPU/softnet values, and the
  later `mv7` cases confirm the path. The host p7b counters for those five are
  missing.
* The p7b receiver is a virtio guest; the hypervisor/virtio layer is not
  observable. The generator and receiver share the production 1 GbE link; the
  link is not saturated (58k x 113 B ~ 52 Mbps).
* Single runs per cell; no median/range. The generator's `sendmmsg` rate is
  the socket-accepted rate; the ER-X counters are the wire rate.
* The p7b has no socket on UDP 9999; its ICMP port-unreachable replies are
  rate-limited (`icmp_ratelimit=1000`), so the return load is small but not
  zero.
* The host `pktgen` module/device was removed after the IPsec probe; the
  `udpgen` C source is committed at `../../../udpgen.c`.

## 5. Reproduce

Run `udpgen` inside the host `p7a` namespace:

```
sudo ip netns exec p7a ./udpgen 203.0.113.2 9999 64 10 20000 1 198.51.100.2 9999
```

`options=1` is the record-route software path; `0` is the HNAT control. The
ER-X 1 Hz monitor (`monitor.sh`) supplies CPU/softnet/root counters; the p7b
counters are read in its namespace. SHA-256 checksums are in `SHA256SUMS`.
