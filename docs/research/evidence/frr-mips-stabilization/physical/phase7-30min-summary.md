# Physical thirty-minute stability run

Date: 2026-11-29. Corrected MGMTd build on the physical ER-X, one reference
VTEP, VNI 5001, tenant `2001:db8:60::/64`.

| Metric | Result |
|---|---|
| Monitor samples | 411 (5 s interval) |
| Sampler snapshots | 70 (30 s interval) |
| Tenant probes | 70/70 `tenant_ping=ok`, 0 failures |
| BGP EVPN session | Established, up 36:31 at collection; 3 prefixes received / 3 sent |
| VNI 5001 | L2 on `vxe6`, bridge `bre6`, 1 remote VTEP |
| EVPN MACs | 2 (1 local, 1 remote) |
| Max aggregate PSS | 24,314 kB |
| Max aggregate RSS | 33,680 kB |
| Min `MemAvailable` | 79,304 kB |
| Min NAND free | 117,468 kB |
| Max experimental log size | 12 kB |
| Max steady-state CPU | 0% (after the startup window) |
| SIGBUS / alignment events | 0 |
| `NB_OP_CHANGE` | 0 |
| `BE-client` errors | 0 |
| Production config SHA-256 | `92aaf640…c174cd` unchanged |

The daemon set was the same three processes (mgmtd, zebra, bgpd) throughout.
The production BGP session and Route64 state were not touched.
