# Cleanup and production restoration verification

Date: 2026-11-29. Raw output is retained privately; this summary contains no
production addresses.

## Experimental teardown

| Check | Result |
|---|---|
| Experimental namespace `vxres6` | removed |
| `mv6` / `bre6` / `vxe6` / `tne6` | absent from the default namespace |
| Experimental `::5e1x` addresses | absent |
| mgmtd / zebra / bgpd / sampler / watchdog | no experimental processes remain |
| `/root.dev/vxres-20261129b`, `/tmp/vxres6` | removed |
| Reference containers `vxref6a`, `vxref6b` | removed |
| Host macvlans `mvr6a`, `mvr6b` | absent |
| Docker macvlan network `vxlan6net` | absent |
| Target capture/client helper files | removed |

## Production verification

| Check | H0 | After cleanup |
|---|---|---|
| `/config/config.boot` SHA-256 / size | `92aaf640…c174cd` / 51,840 B | identical |
| Network namespaces | 0 | 0 |
| Production BGP neighbors / Established | 2 / 1 | 2 / 1 |
| IPv4 routes | 11 | 11 |
| IPv6 routes | 18 (2 BGP) | 18 (2 BGP) |
| Firewall rule counts (IPv4/IPv6) | 157 / 141 | 157 / 141 |
| ipsets | 35 | 35 |
| Kernel OOM/alignment/call-trace/watchdog lines | 0 | 0 |
| `MemAvailable` | 101,012 kB | 102,436 kB |
| NAND free | 127,616 kB | 127,432 kB |
| `/tmp` free | 126,572 kB | 120,344 kB |
| Load | 1.93 / 1.53 / 1.48 | 1.60 / 1.77 / 1.64 |
| Management SSH | working | working |

The counter-inclusive `iptables-save`/`ip6tables-save` hashes differ because
packet/byte counters changed; the rule counts and 35 ipsets match H0. No
production route, interface, policy rule or firewall rule was overwritten
with a historical snapshot. The existing Route64 VXLAN and production BGP
session were not modified.

No unresolved cleanup condition remains. The experiment used only the owned
namespace, staging directory, reference containers and the documented macvlan
path.
