# Physical ER-X H0 baseline (sanitized)

Captured 2026-11-29 before the experiment. Raw output and the production
configuration backup are retained privately off-repository.

| Item | Value |
|---|---|
| Platform | Ubiquiti EdgeRouter X, ER-e50 |
| Firmware | EdgeOS 3.0.1, build 5862409 |
| Kernel | Linux 4.14.54-UBNT, MIPS32r2, 4 CPUs |
| Uptime / load | 2 days 20:35; 1.93 / 1.53 / 1.48 |
| RAM | 253,192 kB total; 101,012 kB `MemAvailable`; no swap |
| Slab / SUnreclaim / Shmem | 29,916 / 18,848 / 4,420 kB |
| NAND | 220,080 kB total; 127,616 kB free |
| `/tmp` tmpfs | 126,596 kB total; 126,572 kB free |
| Production config | `/config/config.boot`, 51,840 bytes, SHA-256 `92aaf640…c174cd` |
| Production BGP | 2 neighbors, 1 Established |
| IPv4 routes | 11 |
| IPv6 routes | 18, including 2 BGP and 2 FIB |
| IP rules | 10 |
| Firewall | 157 IPv4 + 141 IPv6 rules, 35 ipsets |
| Network namespaces | none |
| Experimental processes / staging | none |
| Kernel error scan | 0 OOM/call-trace/alignment/watchdog lines |
| Modules | `vxlan`, `bridge`, `veth`, `8021q` loaded |
| cgroup memory controller | absent (`/sys/fs/cgroup` is a read-only tmpfs; no `memory` hierarchy) |
| Recovery | key-based SSH and passwordless sudo verified; serial console and backup router available |
| Config backup | copied off-device; local SHA-256 and size match the on-device file |

The host-facing production LAN VLAN interface is described generically here;
its name, the production `/64`, serial number, interface MACs and BGP peer
addresses are withheld. All experiment addresses use new `::5e11`/`::5e12`
suffixes; tenant addresses use `2001:db8:60::/64`.
