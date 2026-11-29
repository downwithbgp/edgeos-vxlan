# Physical two-hour stability run

Date: 2026-11-29. Corrected MGMTd build on the physical ER-X, one reference
VTEP, VNI 5001, tenant `2001:db8:60::/64`.

The two-hour milestone is measured from daemon start (continuous runtime
covering the five- and thirty-minute sub-windows), not from a restart.

| Metric | Result |
|---|---|
| Continuous daemon uptime at collection | 2:00:36 |
| Monitor samples | 1,360 (5 s interval) |
| Sampler snapshots | 234 (30 s interval) |
| Tenant probes | 234/234 `tenant_ping=ok`, 0 failures |
| BGP EVPN session | Established; 3 prefixes received / 3 sent |
| VNI 5001 | L2 on `vxe6`, bridge `bre6`, 1 remote VTEP |
| EVPN MACs | 2 (1 local, 1 remote) |
| Max aggregate PSS | 24,314 kB |
| Max aggregate RSS | 33,680 kB |
| Min `MemAvailable` | 79,004 kB |
| Min NAND free | 117,328 kB |
| Max experimental log size | 12 kB |
| Max steady-state CPU | 1% (after the startup window) |
| SIGBUS / alignment events | 0 |
| `NB_OP_CHANGE` | 0 |
| `BE-client` errors | 0 |
| Production config SHA-256 | `92aaf640…c174cd` unchanged |
| Production `MemAvailable` at collection | 87,088 kB |

The three experimental processes (mgmtd, zebra, bgpd) remained the same PIDs
throughout. The aggregate watchdog never fired. The run is not a claim of
unlimited stability; it is a bounded two-hour observation on one ER-X.
