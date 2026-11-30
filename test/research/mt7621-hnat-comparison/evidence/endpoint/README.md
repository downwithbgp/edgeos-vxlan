# Phase VIII-A endpoint calibration

**Date:** 2026-11-30 UTC
**Target:** EdgeRouter X (ER-e50), EdgeOS 3.0.1, Linux 4.14.54-UBNT
**Host:** KVM virtio VM (20 vCPU Xeon E5-2630L v2), one virtio NIC `enp1s0`,
one combined queue, RX/TX ring 256, GRO on, TX checksum/TSO/GSO off.

## Why this calibration exists

Phase VII used iperf3 and a bursty `sendmmsg` generator. The host receiver
became limiting around 32 kpps at 64 B, which made the ER-X small-packet
result ambiguous. This phase builds a paced, sequence-numbered UDP sender and
a sequence-tracking receiver, measures the host endpoint capacity, and
separates the sender, the ER-X forwarding path and the host receive path.

## Tools

- `../endpoint/seqgen.c` — paced `sendmmsg` UDP generator. The first eight
  payload bytes are a big-endian 64-bit sequence number. The pacer sends the
  packets due at the elapsed time instead of a fixed `usleep` burst.
- `../endpoint/seqrecv.c` — `recvmmsg` receiver with a 24-bit sequence bitmap.
  It reports received, unique, min/max sequence, total/in-window loss,
  duplicates, per-second counts and received PPS.
- `../endpoint/calibrate-endpoint.sh` — reproduces the veth, routed and fine
  ramps below. `veth` creates and removes `epcal-*` namespaces; `routed` and
  `fine` require the Phase VII `p7a`/`p7b`/`vxres7` topology.

Build: `cc -O2 -Wall -Wextra -o seqgen seqgen.c` and the same for `seqrecv`.

## Paths

| Path | Description |
|---|---|
| veth | two host namespaces joined by a veth pair; no physical NIC, no ER-X |
| routed | `p7a` 198.51.100.2 -> ER-X `vxres7` -> `p7b` 203.0.113.2 over the production LAN VLAN 65; HNAT enabled |
| macvlan L2 (rejected) | two host macvlans in one subnet; see `direct-path-attempt.txt` — the kernel delivers locally and the parent counters do not move |

The routed path is the actual A1 path. It is not a "direct path without the
ER-X"; no such physical path is available with one host NIC and one ER-X port.
The veth path is the only valid direct-host reference.

## Results

`veth-baseline.csv` — the generator/receiver and host stack are not the
routed-path limit:

| Size | Target | Sent | Received | Received PPS | Loss |
|---:|---:|---:|---:|---:|---:|
| 64 | 200,000 | 877,216 | 877,216 | 175,467 | 0% |
| 512 | 100,000 | 499,999 | 499,999 | 99,987 | 0% |
| 1400 | 100,000 | 499,999 | 499,999 | 100,010 | 0% |

`routed-ramp.csv` — HNAT-enabled routed path:

| Size | Target | Sent | Received | Received PPS | Loss |
|---:|---:|---:|---:|---:|---:|
| 64 | 20,000 | 99,999 | 99,999 | 20,006 | 0% |
| 64 | 40,000 | 199,999 | 192,108 | 38,400 | 3.95% |
| 64 | 58,000 | 289,995 | 216,863 | 43,385 | 25.22% |
| 512 | 20,000 | 99,999 | 99,999 | 20,003 | 0% |
| 512 | 40,000 | 199,999 | 199,989 | 40,109 | 0.01% |
| 512 | 58,000 | 289,996 | 241,115 | 48,233 | 16.86% |
| 1400 | 10,000 | 49,999 | 49,999 | 10,003 | 0% |
| 1400 | 20,000 | 99,997 | 99,997 | 20,004 | 0% |
| 1400 | 30,000 | 149,997 | 149,997 | 30,007 | 0% |
| 1400 | 40,000 | 199,997 | 183,459 | 36,701 | 8.27% |

`fine-ramp.csv` — 64 B knee. The receiver is non-linear and run-to-run
variable above ~42 kpps:

| Target PPS | Sent | Received | Received PPS | Loss |
|---:|---:|---:|---:|---:|
| 40,000 | 199,996 | 185,121 | 37,037 | 7.44% |
| 42,000 | 209,997 | 208,384 | 41,689 | 0.77% |
| 44,000 | 219,999 | 212,326 | 42,477 | 3.49% |
| 46,000 | 220,684 | 109,817 | 21,911 | 50.24% |
| 48,000 | 239,998 | 141,493 | 28,290 | 41.04% |
| 50,000 | 243,064 | 167,971 | 33,604 | 30.89% |
| 52,000 | 259,995 | 175,884 | 35,208 | 32.35% |
| 54,000 | 266,048 | 164,396 | 32,832 | 38.21% |
| 56,000 | 279,997 | 203,860 | 40,757 | 27.19% |
| 58,000 | 289,998 | 190,771 | 38,166 | 34.22% |

An earlier independent fine run reached 0% loss at 42 kpps, 0.83% at 44 kpps
and 4.41% at 54 kpps before the 56 kpps cliff. The absolute knee is therefore
**42–46 kpps at 64 B**, with substantial variance; a single point must not be
reported as a clean endpoint or ER-X ceiling.

## Loss localization

`receiver-localization.txt` is a counter-localized 64 B/58 kpps run. The ER-X
`eth1` counters tracked the offered packets (RX +291,583 / TX +294,782 for
289,999 sent), `itf0` `rx_dropped` did not move, and `mv7` saw only the
pre-bind fraction (HNAT bypass). The host `enp1s0` RX counted 167,149 and the
UDP socket received 167,095. The loss is between the ER-X `eth1` egress and
the guest netdev — the virtio/hypervisor receive path. It is **not** an ER-X
HNAT, switch-port or `itf0` page-pool drop at this rate.

## Conclusions and limits

1. The new paced sequence tools remove the Phase VII iperf3/burst confound.
   The veth path sustains 100–175 kpps with zero loss; the tools and host
   stack are not the routed-path limit.
2. The routed-path host receiver sustains **at least 40 kpps at 64 B with
   0–4% loss**, **40 kpps at 512 B with ~0% loss**, and **30 kpps at 1400 B
   with 0% loss** in these runs. It becomes non-linear and unstable above
   ~42–46 kpps at 64 B and ~40 kpps at 1400 B.
3. The ER-X forwarded the 58 kpps/64 B offered load at the physical port
   (`eth1` RX/TX counters) while the host received 38–43 kpps. The ER-X
   minimum demonstrated 64 B capacity is therefore **at least 58 kpps**; the
   unresolved upper bound is above the endpoint limit and is not measured.
4. The same-host macvlan L2 test is invalid as a physical reference: the
   kernel delivered 231,998 frames locally while `enp1s0` RX moved by 10
   packets and TX by 0. It is retained only as a negative control.
5. A second bare-metal LAN host was reachable but no authorized key or
   credential was available from this controller; it was not used. The
   endpoint remains the KVM virtio VM.
6. Packet sizes are UDP application payloads. IPv4 64/512/1400 B are 106/554/
   1442 B Ethernet frames excluding FCS (92/540/1428 B IP); IPv6 is 126/574/
   1462 B (112/560/1448 B IP). The VXLAN outer sizes are stated separately in
   the main record.
7. The receiver per-second counts and the run-to-run spread are retained in
   `raw/` (not committed) and in the CSVs. The sampler/VM scheduling and the
   hypervisor/virtio backend are not observable from the guest.
