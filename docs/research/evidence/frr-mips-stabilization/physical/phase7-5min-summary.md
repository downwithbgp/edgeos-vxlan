# Physical five-minute functional/stability run

Date: 2026-11-29. Corrected MGMTd build on the physical ER-X, one reference
VTEP, VNI 5001, tenant `2001:db8:60::/64`.

| Metric | Result |
|---|---|
| Monitor samples | 69 (5 s interval) |
| Sampler snapshots | 11 (30 s interval) |
| Tenant probes | 11/11 `tenant_ping=ok`, 0 failures |
| BGP EVPN session | Established; 3 prefixes received / 3 sent |
| VNI 5001 | L2 on `vxe6`, bridge `bre6`, 1 remote VTEP |
| EVPN MACs | 2 (1 local, 1 remote) |
| Max aggregate PSS | 24,314 kB |
| Max aggregate RSS | 33,680 kB |
| Min `MemAvailable` | 85,116 kB |
| Min NAND free | 117,468 kB |
| Max experimental log size | 12 kB |
| Max sampled CPU | 52% (startup sample); steady state 0% |
| SIGBUS / alignment events | 0 |
| `NB_OP_CHANGE` | 0 |
| `BE-client` errors | 0 |

The 52% CPU sample is the daemon-startup interval; all later samples are 0%.
The run is a functional/stability smoke, not the longer stability milestone.
