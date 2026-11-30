# Phase VII-A evidence corrections (2026-11-30)

This directory is additive. The Phase VII-A commit `1baf4a2` and its original
evidence are preserved; nothing here rewrites the retained JSON or CSV files.

## 1. The original "IPv4 baseline" was an IPv6 run

All three `BASELINE-4-*` JSON files record
`start.connecting_to.host = 2001:db8:7a::1` and
`start.connected[0].remote_host = 2001:db8:7a::1`:

| Original case | Recorded endpoint | Actual family | Verdict |
|---|---|---|---|
| `BASELINE-4-tcp1` | `2001:db8:7a::1` | IPv6 | not an IPv4 baseline |
| `BASELINE-4-udp64-50m` | `2001:db8:7a::1` | IPv6 | not an IPv4 baseline |
| `BASELINE-4-udp1402-50m` | `2001:db8:7a::1` | IPv6 | not an IPv4 baseline |

The cause is in the Phase VII-A `vxlan-static.sh`: its `measure()` function
hard-coded `-B 2001:db8:7a::1` and passed family `6` to `measure.sh` for both
underlays. The helper is corrected to use the underlay-family address
(`$E_UNDER`) and family (`$UNDERLAY`). The original 372 Mbps figure therefore
must not be used as an IPv4 baseline.

Corrected direct IPv4 endpoint runs (2026-11-30T00:50Z, ER-X `vxres7`, host
`p7a`, `hw_nat=1`, same topology as Phase VII-A):

| Case | Offered / received | Loss | `mv7` RX/TX | `eth1` RX/TX | ER-X CPU / CPU0 |
|---|---|---|---|---|---|
| `BASELINE-v4-tcp1` | 510.6 / 506.8 Mbps | — | 440,444/11,554 | 441,230/13,322 | 53.0% / 64.7% |
| `BASELINE-v4-udp64-50m` | 42.0 / 5.1 Mbps | 0* | 668,534/12 | 820,462/858 | 65.4% / 82.3% |
| `BASELINE-v4-udp1402-50m` | 50.0 / 49.8 Mbps | 0% | 44,602/12 | 48,658/10,805 | 16.2% / 11.6% |

\*The ER-X userspace endpoint reports 0% loss even when its received rate is far
below the offered rate; the received rate is the usable figure for 64 B.

The corrected comparisons are therefore V06 IPv6-underlay 183 Mbps vs a direct
IPv6 endpoint baseline of 558 Mbps (~3.05×), and V01 IPv4-underlay 214 Mbps vs a
direct IPv4 endpoint baseline of 510.6 Mbps (~2.39×). These baselines are
direct ER-X userspace endpoints, not matched tenant/transit paths; the endpoint
cost is present on both sides. The matched static-vs-VXLAN and static-vs-EVPN
comparisons remain Phase VII-B work.

## 2. `itf0` `rx_dropped` attribution

The original report said the ~224k `itf0` rise occurred "during the HNAT
matrix". The retained monitor logs show the opposite:

| Window | `itf0` RX dropped | Delta |
|---|---|---|
| H0 baseline | 6,695 | — |
| Endpoint diagnostic (`endpoint-test.sh`, ~23:17–23:21) | 231,341 | **+224,646** |
| HNAT matrix (23:30–23:52), all 37 rows | 231,341 constant | **0** |
| Software ICMP/bridge (23:53–00:06) | 231,341 constant | 0 |
| `BASELINE-6-udp64-50m` | 231,341 → 276,400 | +45,059 |
| `V06-udp64-50m` | 276,400 → 711,921 | +435,521 |
| `BASELINE-4-udp64-50m` (the mislabeled IPv6 run) | 711,921 → 762,741 | +50,820 |
| `V04-udp64-50m` | 762,741 → 1,133,710 | +370,969 |
| Corrected `BASELINE-v4-udp64-50m` | (fresh run) | +152,033 |

`itf0` is the `mtk_soc_eth` GMAC netdev. Its `rx_dropped` is incremented only in
`fe_poll_rx()` when `page_frag_alloc()` fails (`mtk_eth_soc.c:1045`); it is a
CPU-path RX-ring/page-pool signal. The HNAT transit matrix bypasses the CPU and
shows zero `itf0`, `eth1` and `switch0.65` drop deltas. The 64 B userspace
endpoint cases are CPU-path tests and do increment `itf0`; they do not establish
the location of the HNAT transit loss. The original "the small-packet
hardware-path loss correlates with a ~224k `itf0` increase" statement is
withdrawn. Phase VII-B B1 must characterize the HNAT small-packet loss with
progressive offered-load ramps and host-side counters.

`monitor-summary.csv` contains the per-case derived counter table used for this
audit. The raw logs remain off-device (see §5).

## 3. CPU normalization

`erx_cpu_pct` is the aggregate `/proc/stat` busy percentage over the case
window:

`100 * (total - idle - iowait) / total`, summed over the four logical CPUs.

100% means all four logical CPUs busy. `erx_cpu0_pct` is the same calculation
for CPU0 only. The target is two physical 1004Kc cores with two SMT threads
each; aggregate 25% is approximately one logical CPU, and aggregate 50% is
approximately one physical core's two threads. It is not four independent
execution units. `host_cpu_pct`/`remote_cpu_pct` are iperf3's process/thread
CPU utilization, not normalized to a core count.

## 4. Rate, packet-size and packet-rate units

The tables use iperf3 payload/goodput rates:

* TCP `bits_per_second` is application payload goodput.
* UDP `bits_per_second` is UDP payload; `size` is UDP payload.
* Ethernet frame = payload + 8 (UDP) + 20/40 (IPv4/IPv6) + 14 (Ethernet),
  excluding FCS. A 1400 B IPv4 UDP payload is a 1442 B frame; with
  FCS/preamble/IFG the line is ~1466 B, about 1.065× the payload rate.
* Offered PPS = `sum_sent.packets / seconds`. Received PPS =
  `sum_received.bytes / size / seconds`. The userspace endpoint reports 0%
  loss even when received bytes are far below offered bytes, so the received
  rate/PPS is the usable figure there.

Examples from the HNAT transit matrix: `P01h-udp64-50m` sent 51.2 kpps and
received 15.0 kpps (69.7% loss); `P01h-udp512-50m` sent 12.2 kpps and received
10.0 kpps (17.8% loss); `P01h-udp1400-400m` sent 35.7 kpps and received 35.7
kpps (0% loss). The "offered" rate is the actual sender rate, not the requested
`-b` value.

## 5. Checksums and evidence boundary

`../SHA256SUMS` covers 54 committed files (50 JSON + 4 CSV);
`sha256sum -c SHA256SUMS` passes. The raw monitor logs, `.err` files, ping and
capture output are outside the repository by `.gitignore` and are retained
off-device. The `monitor_log`/`json` columns in the original CSVs are local
pointers, not repository paths. This directory's `SHA256SUMS` covers the
corrected JSON files, the corrected CSV, `monitor-summary.csv` and this README.
`monitor-summary.csv` is derived from the off-device monitor logs; it is a
compact audit artifact, not a replacement for the raw logs.

## 6. Phase VII-B B0 fresh baseline

At the start of Phase VII-B (2026-11-30, label `20261130T0100Z`) the fresh
baseline matched H0:

* `/config/config.boot` SHA-256 `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd`,
  51,840 B, verified off-device;
* normalized firewall SHA-256 `8a2d926c…` (IPv4) / `a792dff0…` (IPv6),
  157 IPv4 rules, 141 IPv6 rules, 35 ipsets;
* `MemTotal` 253,192 kB, `MemAvailable` 127,700 kB, conntrack 0,
  passwordless sudo OK;
* `hw_nat=1`; research namespace `vxres7` and host `p7a`/`p7b` up; tenant ping
  0% loss;
* no production route, firewall, interface, offload, affinity or kernel module
  change.

The corrected IPv4 baseline above was measured after this fresh baseline.
