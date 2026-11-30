# Phase VII-B B1 evidence: HNAT boundary and small-packet loss

Status: 2026-11-30 UTC. Branch `research/mt7621-forwarding-performance`; the
Phase VII-A correction commit is `aa91a0e`. Research-only evidence; all
addressing is documentation-only.

The committed files are the flow JSONs, sanitized route/firewall/ping state,
the first-packet captures, the ramp summaries, and the failed-case note. The
raw 1 Hz monitor logs remain off-device; `ramp-summary.csv` and
`ramp-monitor-summary.csv` are the derived audit tables. The host is a virtio
VM; the hypervisor-side counters are not available from the guest.

## 1. Boundary controls

| Control | Change | Result | Evidence |
|---|---|---|---|
| Route before flow | `203.0.113.0/24` deleted before an ICMP flow | 100% loss; route restored -> 0% loss, 5/5 | `negative-route-drop.txt`, `negative-route-restore.txt` |
| Route mid-flow | 50 Mbps UDP; route deleted at t=10 s, restored at t=20 s | 50 Mbps and 0% loss throughout; 133,925 packets | `boundary-udp50.json`, `boundary-route-at-del.txt`, `boundary-route-at-add.txt` |
| Firewall before flow | `vxres7` FORWARD DROP `203.0.113.2` before an ICMP flow | 100% loss; rule counted 5 packets/420 B; removed -> 0% loss, 5/5 | `negative-fw-drop.txt`, `negative-fw-counters.txt`, `negative-fw-restore.txt` |
| Firewall mid-flow | 50 Mbps UDP; DROP rule inserted at t=10 s, removed at t=20 s | 50 Mbps and 0% loss throughout; the rule counted 0 packets | `firewall-udp50.json`, `firewall-rule-during.txt`, `firewall-counters-during.txt`, `firewall-after.txt` |

The mid-flow controls show that a bound HNAT flow preserves the forwarding
decision made before binding and does not re-check a later namespace route or
FORWARD-policy change. The before-flow controls show the same changes are
effective for the software/ICMP path; the difference is the hardware flow, not
a broken control. This is a policy caveat: HNAT can bypass namespace routing
and firewall changes after a flow is bound.

## 2. First-packet and interface boundary

Flow: 10 Mbps UDP, 1400 B, 20 s, 17,857 packets, 0% loss. Counter deltas over
the flow:

| Counter | RX packets | TX packets |
|---|---|---|
| `mv7` (vxres7 macvlan) | +118 | +97 |
| `switch0.65` (VLAN SVI) | +4,267 | +4,268 |
| `itf0` (`mtk_soc_eth` GMAC) | +43,012 | +42,877 |
| `eth1` (switch port) | +25,637 | +35,038 |

Flow-specific packet-socket captures (`host 203.0.113.2`):

| Interface | Flow packets captured |
|---|---|
| `mv7` | 40 then the filter timed out |
| `switch0.65` | 40 then the filter timed out |
| `itf0` | 0 |
| `eth1` | 0 |
| p7a `mva7` | 40 |
| p7b `mvb7` | 40 |

`firstpkt-mv7.txt`/`firstpkt-sw65.txt` show the MAC rewrite:
`3e:d0:6c:e1:7e:b5 > f2:69:d9:f3:44:cb` (p7a to the ER-X research macvlan),
then `f2:69:d9:f3:44:cb > 4e:0b:17:af:ad:87` (ER-X to p7b). The research
macvlan MACs are not production hardware addresses.

The Linux packet sockets on `mv7`/`switch0.65` see only the initial packets;
the `itf0`/`eth1` packet sockets see none of the steady flow even though their
driver counters continue to increment. `itf0` is the `mtk_soc_eth` GMAC netdev;
its `rx_dropped` increments only in `fe_poll_rx()` on `page_frag_alloc()`
failure (`mtk_eth_soc.c:1045`). It is a CPU-path page-pool signal, not a
proof of the HNAT path or of the transit loss point. The vendor FOE/PPE table is
not exposed: `/proc/mt7621/hw_nat` is only the enable bit, `ethtool -S eth1`
has NIC counters only, and there is no `swconfig`. The hardware flow state is
therefore inferred from the source (`PpeTxHandler` -> `PpeSetEntryBind`, binding
threshold 30), the counter split, the packet-socket visibility and the controls,
not read directly.

## 3. Small-packet offered-load ramp

10 s per case, 2 s cooldown. `sent`/`recv` are iperf3 UDP payload rates;
`mvb7` is the host macvlan RX packet delta; `ER-X eth1 rx/tx` are the physical
port packet deltas; `host rcv` is the `UdpRcvbufErrors` delta. The full 14-case
table is in `ramp-summary.csv`; the per-case CPU/softnet data are in
`ramp-monitor-summary.csv`.

| Size | Requested | Sent / recv Mbps | Sent / recv pps | Loss | Host `mvb7` RX | ER-X `eth1` RX/TX | Host rcv err | ER-X CPU |
|---|---|---|---|---|---|---|---|---|
| 64 | 20M | 20.0 / 19.2 | 39,057 / 37,405 | 4.2% | 375,089 | 387,239 / 386,428 | 946 | 8.7% |
| 64 | 40M | 36.8 / 7.5 | 71,945 / 14,659 | 79.5% | 149,452 | 700,113 / 700,018 | 2,663 | 9.6% |
| 64 | 80M | 36.0 / 7.4 | 70,269 / 14,450 | 78.8% | 146,265 | 679,192 / 679,073 | 1,522 | 10.0% |
| 128 | 40M | 40.0 / 39.0 | 39,057 / 38,084 | 2.5% | 386,857 | 367,106 / 366,040 | 5,929 | 9.2% |
| 128 | 80M | 68.2 / 19.9 | 66,629 / 19,440 | 70.1% | 202,219 | 619,655 / 620,033 | 7,546 | 12.0% |
| 256 | 80M | 80.0 / 53.4 | 39,057 / 26,090 | 32.9% | 277,088 | 393,841 / 397,752 | 15,801 | 15.5% |
| 256 | 160M | 125.2 / 31.4 | 61,118 / 15,345 | 74.2% | 158,556 | 612,170 / 618,968 | 4,891 | 12.0% |
| 512 | 160M | 160.0 / 144.6 | 39,058 / 35,295 | 9.6% | 357,225 | 394,308 / 392,535 | 4,182 | 12.1% |
| 1400 | 400M | 400.0 / 344.1 | 35,710 / 30,725 | 13.9% | 330,209 | 348,841 / 384,675 | 22,849 | 15.1% |

The 64 B/10M, 128 B/20M, 256 B/40M, 512 B/80M and 1400 B/200M cases were
essentially lossless (0.0-0.1%). The loss onset is around 20-25 kpps; the
receiver's usable rate is roughly 20-25 kpps at 64-256 B and ~35 kpps at
512-1400 B. The requested rates above 80M at small sizes are capped by the
sender/receiver pair; `sent` is the actual rate.

Localization:

* In the high-loss cases the ER-X `eth1` RX/TX counters track the offered
  packet count (within background/measurement), while the host `enp1s0` and
  `mvb7` RX counters are much lower (e.g. 149k of 700k at 64 B/40M).
* The guest `UdpRcvbufErrors`/`UdpInErrors` deltas account for only a small
  fraction of the missing packets (2.7k of ~570k at 64 B/40M); the host
  `mvb7` `rx_dropped` is 0 and the guest `softnet_stat` dropped count is 0.
* The ER-X `itf0`/`eth1` drop, `ethtool` `rx_overflow`/`tx_skip`, qdisc
  dropped and overlimit counters are 0; the ER-X CPU is 8-15% aggregate,
  CPU0 5-20%; ER-X softnet drops are 0 and time_squeeze is small.
* The loss is therefore between the ER-X `eth1` egress and the guest
  `enp1s0` ingress. The available guest counters cannot separate the shared
  physical link, the hypervisor/virtio backend and the guest virtio RX. It is
  not an ER-X HNAT/switch-port drop and not a guest UDP socket drop.

The Phase VII-A statement that the small-packet loss is a hardware/switch
queue/port limitation is withdrawn. The historical `itf0` rise was the
ER-X userspace endpoint diagnostic (see `../../corrections/README.md`), not the
transit ramp; `itf0` drops are 0 throughout this ramp.

Failed cases: `u512-320m` (client `unable to receive results`; the server log
shows 410 MB/344 Mbps and 49,798/357,120 lost, 14%) and `u64-80m-w4m`
(`socket buffer size not set correctly`; the requested 4M receive buffer
exceeds the namespace `rmem_max`). Both are recorded in `ramp-failures.txt`
and the partial JSONs; neither is used as a valid performance point.

## 4. Source anchors

* `drivers/net/ethernet/mediatek/mtk_eth_soc.c:1045` - `itf0` `rx_dropped`
  increment on `page_frag_alloc()` failure.
* `net/nat/hw_nat/ra_nat.c:854` - `PpeRxHandler`; `:2535` - `PpeTxHandler`;
  `PpeSetEntryBind` at the `HIT_UNBIND_RATE_REACH` path. The E50 defconfig
  sets `CONFIG_RA_HW_NAT_BINDING_THRESHOLD=30`.
* `/proc/mt7621/hw_nat` is only the enable bit; the FOE table is not exposed.

## 5. Reproduce

The commands used the Phase VII-A helpers plus the session scripts:
`monitor.sh` for the 1 Hz ER-X log; `iperf3 -c 203.0.113.2 -u -l <size> -b
<rate> -t 10 --json` from `p7a`; `tcpdump -i <iface> -nn -e -c 40` with the
remote shell timeout wrapper (EdgeOS has no `timeout`); and
`ip netns exec vxres7 iptables/ip route` for the owned-namespace controls.
The route and firewall were restored after each control; `iptables -S` and
the route table were verified empty/restored. SHA-256 checksums are in
`SHA256SUMS`.
