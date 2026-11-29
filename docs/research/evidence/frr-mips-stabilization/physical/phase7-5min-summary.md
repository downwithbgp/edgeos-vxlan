# Physical five-minute functional/stability run

Date: 2026-11-29. Corrected MGMTd build on the physical ER-X, one reference
VTEP, VNI 5001, tenant `2001:db8:60::/64`. Values are KiB; MiB = KiB / 1024.
`MemAvailable` is system-wide; aggregate PSS is proportional shared-process
accounting, not a disjoint allocation.

| Metric | Result |
|---|---|
| Monitor samples | 69 (5 s interval) |
| Sampler snapshots | 11 (30 s interval) |
| Tenant probes | 11/11 `tenant_ping=ok`, 0 failures |
| BGP EVPN session | Established; 3 prefixes received / 3 sent |
| VNI 5001 | L2 on `vxe6`, bridge `bre6`, 1 remote VTEP |
| EVPN MACs | 2 (1 local, 1 remote) |
| Max aggregate PSS | 24,314 KiB (23.7 MiB) |
| Max aggregate RSS | 33,680 KiB (32.9 MiB) |
| Min `MemAvailable` | 85,116 KiB (83.1 MiB) |
| Min NAND free | 117,468 KiB (114.7 MiB) |
| Max experimental log size | 12 KiB |
| Max sampled CPU | 52% (startup sample); steady state 0% |
| SIGBUS / alignment events | 0 |
| `NB_OP_CHANGE` | 0 |
| `BE-client` errors | 0 |

This is a sub-window of the continuous physical run, not a separate
configuration; scope is one ER-X, one reference VTEP, VNI 5001 and one tenant
prefix.
