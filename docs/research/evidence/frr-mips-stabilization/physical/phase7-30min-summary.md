# Physical thirty-minute stability run

Date: 2026-11-29. Corrected MGMTd build on the physical ER-X, one reference
VTEP, VNI 5001, tenant `2001:db8:60::/64`. Values are KiB; MiB = KiB / 1024.
`MemAvailable` is system-wide; aggregate PSS is proportional shared-process
accounting, not a disjoint allocation.

| Metric | Result |
|---|---|
| Monitor samples | 411 (5 s interval) |
| Sampler snapshots | 70 (30 s interval) |
| Tenant probes | 70/70 `tenant_ping=ok`, 0 failures |
| BGP EVPN session | Established, up 36:31 at collection; 3 prefixes received / 3 sent |
| VNI 5001 | L2 on `vxe6`, bridge `bre6`, 1 remote VTEP |
| EVPN MACs | 2 (1 local, 1 remote) |
| Max aggregate PSS | 24,314 KiB (23.7 MiB) |
| Max aggregate RSS | 33,680 KiB (32.9 MiB) |
| Min `MemAvailable` | 79,304 KiB (77.4 MiB) |
| Min NAND free | 117,468 KiB (114.7 MiB) |
| Max experimental log size | 12 KiB |
| Max steady-state CPU | 0% (after the startup window) |
| SIGBUS / alignment events | 0 |
| `NB_OP_CHANGE` | 0 |
| `BE-client` errors | 0 |
| Production config SHA-256 | `92aaf640…c174cd` unchanged |

The daemon set was the same three processes (mgmtd, zebra, bgpd) throughout.
This is a sub-window of the continuous physical run; scope is one ER-X, one
reference VTEP, VNI 5001 and one tenant prefix.
