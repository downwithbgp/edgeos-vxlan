# Physical controlled EVPN route scaling

Date: 2026-11-29. Corrected MGMTd build on the ER-X, multipoint fabric
(A `PREFIX::5e12`, B `PREFIX::5e13`), VNI 5001, GoBGP 3.37.0 route source at
`PREFIX::5e14` over a real IPv6 EVPN session. Synthetic MAC/IP routes use
`02:00:00:10:xx:xx` and `2001:db8:70::x`; real tenants remain
`2001:db8:60::1/2/3`.

## Measurement method and limits

The injection and withdrawal durations are wall-clock times for a shell loop of
one `gobgp` CLI invocation per route. They include controller-side route
generation, per-route CLI process startup, gRPC submission and loop overhead.
There is no deliberate pacing or sleep in the route loop. They do **not**
isolate BGP transmission time, ER-X `bgpd` processing, netlink programming or
kernel convergence, and they are **not** a measure of intrinsic ER-X
route-processing capacity.

Convergence was polled by reading the imported VNI MAC count once per second.
`at_1s` means the first poll already saw the target count; it is a coarse upper
bound, not a precise convergence timestamp.

## Batches

| Workload | Injection wall time | First poll | VNI MACs | Remote rows | FDB lines on `vxe6` | Withdrawal wall time |
|---|---:|---:|---:|---:|---:|---:|
| 10 synthetic MAC/IP | 1 s | 1 s | 14 | 13 | 47 | 1 s |
| 100 | 12 s | 1 s | 104 | 103 | 315 | 12 s |
| 1,000 | 124 s | 1 s | 1,004 | 1,003 | 3,015 | 126 s |

A second 1,000-route snapshot measured 1,002 remote rows at the instant of
collection and 3,011 FDB lines; the count differences reflect timing and the
aggregate measurement objects below.

## Count semantics

* **Global EVPN RIB:** at 1,000 routes, `show bgp l2vpn evpn` displayed 1,009
  total prefixes. This is aggregate NLRI (synthetic plus real routes), not a
  count of unique remote MACs.
* **Imported VNI:** `show evpn vni 5001` reported 1,003–1,004 MACs including
  the local tenant, and 1,002–1,003 remote rows. This is a different object
  from the global RIB.
* **FDB lines:** `ip -f bridge neigh show dev vxe6 | wc -l` counted 3,011–3,015
  lines. This includes VXLAN self, remote-destination and all-zero flood
  representations; bridge-master entries on `bre6` are not in that per-device
  count. It is **not** a count of unique remote MACs. The full peak listing
  was not retained, so the exact self/master/remote composition cannot be
  reconstructed from the retained evidence.

## Forwarding under load

With the 1,000 synthetic routes installed, the real tenants remained
reachable: ER-X → A `3/3` and ER-X → B `3/3`, 0% loss, ~1 ms. This is a
control-plane/FDB scaling test with a forwarding sanity check, not a
throughput or saturation test.

## Resources

At the 1,000-route snapshot: `MemAvailable` 83,248 KiB (81.3 MiB), aggregate
PSS 19,951 KiB (19.5 MiB), aggregate RSS 23,160 KiB (22.6 MiB), experimental
log 12 KiB, sampled CPU 4%. `MemAvailable` is system-wide and aggregate PSS is
proportional shared-process accounting; they are not disjoint allocations.
No aggregate watchdog stop occurred.

## Residual state

After the batches and withdrawal: VNI 5001 returned to 4 MACs (3 remote), and
the per-device FDB returned to 14 lines. No synthetic route, MAC or FDB
remained in the retained snapshots.

## Target capture

The AF_PACKET helper is an **outer-packet** filter (IPv6/UDP/4789). On `vxe6`,
a VXLAN L2 device, AF_PACKET observes inner Ethernet frames, so zero outer
matches is expected and is not a capture failure; no inner-Ethernet-specific
capture was attempted. On the underlay macvlan `mv6`, the same helper captured
0 outer frames, reproducing the Phase V macvlan/AF_PACKET limitation.
Reference-side `tcpdump` on the underlay remains the outer-packet evidence. No
global library or target utility was replaced.

## Vendor-kernel compatibility observations

* `RTNLGRP_TUNNEL` and `RTNLGRP_BRVLAN` membership returned EINVAL, one each,
  non-fatal.
* No ethtool `NETLINK_GENERIC` family; one fallback log.
* One generic-netlink `RTM_NEWLINK` `ENOENT`, non-fatal.
* `recvmsg overrun`: 0; the qemu-user signature is absent on the target.
* `vxe6`: 1,278 RX / 1,235 TX packets, 0 errors, 20 aggregate TX drops. The
  drops are an aggregate counter and are **not attributed** to any flow,
  capture, scaling batch or cause without further evidence.
* Kernel OOM/alignment/call-trace/watchdog scan: 0.
* No kernel modification was made.
