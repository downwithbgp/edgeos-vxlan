# Physical two-hour stability run

Date: 2026-11-29. Corrected MGMTd build on the physical ER-X, one reference
VTEP, VNI 5001, tenant `2001:db8:60::/64`. Values are KiB; MiB = KiB / 1024.

The two-hour milestone is a **continuous 2:00:36 interval** from daemon start;
the five- and thirty-minute observations are sub-intervals. Scope is one
physical ER-X, one reference VTEP, VNI 5001 and one tenant prefix, with no
route churn or scaling during the two-hour interval. This is not a claim of
unlimited stability or a throughput result.

| Metric | Result |
|---|---|
| Continuous daemon uptime at collection | 2:00:36 |
| Monitor samples | 1,360 (5 s interval) |
| Sampler snapshots | 234 (30 s interval) |
| Tenant probes | 234/234 `tenant_ping=ok`, 0 failures |
| BGP EVPN session | Established; 3 prefixes received / 3 sent |
| VNI 5001 | L2 on `vxe6`, bridge `bre6`, 1 remote VTEP |
| EVPN MACs | 2 (1 local, 1 remote) |
| Max aggregate PSS | 24,314 KiB (23.7 MiB) |
| Max aggregate RSS | 33,680 KiB (32.9 MiB) |
| Min `MemAvailable` | 79,004 KiB (77.2 MiB) |
| Min NAND free | 117,328 KiB (114.6 MiB) |
| Max experimental log size | 12 KiB |
| Max steady-state CPU | 1% (after the startup window) |
| SIGBUS / alignment events | 0 |
| `NB_OP_CHANGE` | 0 |
| `BE-client` errors | 0 |
| Production config SHA-256 | `92aaf640…c174cd` unchanged |
| Production `MemAvailable` at collection | 87,088 KiB (85.0 MiB) |

`MemAvailable` is system-wide; aggregate PSS is proportional shared-process
accounting. They are not disjoint allocations and are not summed here. The
aggregate watchdog never fired; it is a monitoring/termination guard, not a
hard cgroup limit.
