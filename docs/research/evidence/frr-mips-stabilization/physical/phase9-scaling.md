# Physical controlled EVPN route scaling

Date: 2026-11-29. Corrected MGMTd build on the ER-X, multipoint fabric
(A `PREFIX::5e12`, B `PREFIX::5e13`), VNI 5001, GoBGP 3.37.0 route source at
`PREFIX::5e14` over a real IPv6 EVPN session. Synthetic MAC/IP routes use
`02:00:00:10:xx:xx` and `2001:db8:70::x`; real tenants remain
`2001:db8:60::1/2/3`.

| Workload | Injection | Convergence | VNI MACs | Remote rows | Installed FDB lines | Withdrawal |
|---|---:|---:|---:|---:|---:|---:|
| 10 synthetic MAC/IP | 1 s | 1 s | 14 | 13 | 47 | 1 s |
| 100 | 12 s | 1 s | 104 | 103 | 315 | 12 s |
| 1,000 | 124 s | 1 s | 1,004 | 1,003 | 3,015 | 126 s |

At the 1,000-route snapshot, `show bgp l2vpn evpn` displayed **1,009 global
EVPN prefixes**; the imported VNI held **1,003 MACs** (1,002 remote rows at
that instant); the target bridge/VXLAN had **3,011 FDB lines**. The GoBGP
neighbor reported 1,000 received prefixes. These are distinct measurements,
not one capacity number.

## Forwarding under load

With the 1,000 synthetic routes installed, the real tenants remained
reachable: ER-X → A `3/3` and ER-X → B `3/3`, 0% loss, ~1 ms. This is a
control-plane/FDB scaling test with a forwarding sanity check, not a
throughput or saturation test.

## Resources

At the 1,000-route snapshot: `MemAvailable` 83,248 kB, aggregate PSS
19,951 kB, aggregate RSS 23,160 kB, experimental log 12 kB, sampled CPU 4%.
No aggregate watchdog stop.

## Residual state

After the batches and withdrawal: VNI 5001 returned to 4 MACs (3 remote),
and the FDB returned to 14 lines. No synthetic route, MAC or FDB remained.

## Target capture

The AF_PACKET helper captured **0** outer VXLAN frames on both `mv6`
(production-LAN macvlan) and `vxe6`. This reproduces the Phase V limitation:
the production-LAN macvlan does not expose the outer VXLAN frames to
AF_PACKET in this namespace, and `vxe6` carries inner tenant frames rather
than outer UDP/4789. Reference-side `tcpdump` remains the outer-packet
evidence. No global library or target utility was replaced.

## Vendor-kernel compatibility observations

* `RTNLGRP_TUNNEL` and `RTNLGRP_BRVLAN` membership: one EINVAL each,
  non-fatal; unchanged from Phase V.
* No ethtool `NETLINK_GENERIC` family: one fallback log; non-fatal.
* One generic-netlink `RTM_NEWLINK` `ENOENT` log line; non-fatal.
* `recvmsg overrun`: 0; the qemu-user signature is absent.
* `vxe6`: 1,278 RX / 1,235 TX packets, 0 errors, 20 aggregate TX drops
  (counter not attributed to tested flows).
* Kernel OOM/alignment/call-trace/watchdog scan: 0.
* No kernel modification was made.
