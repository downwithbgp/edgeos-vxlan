# Cleanup and production restoration verification

Date: 2026-11-29. Raw output is retained privately; this summary contains no
production addresses. Values are KiB from `/proc`/`df`; MiB = KiB / 1024.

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
| Firewall `-A` rule counts (IPv4/IPv6) | 157 / 141 | 157 / 141 |
| ipsets | 35 | 35 |
| Kernel OOM/alignment/call-trace/watchdog lines | 0 | 0 |
| `MemAvailable` | 101,012 KiB (98.6 MiB) | 102,436 KiB (100.0 MiB) |
| NAND free | 127,616 KiB (124.6 MiB) | 127,432 KiB (124.4 MiB) |
| `/tmp` free | 126,572 KiB (123.6 MiB) | 120,344 KiB (117.5 MiB) |
| Load | 1.93 / 1.53 / 1.48 | 1.60 / 1.77 / 1.64 |
| Management SSH | working | working |

No production route, interface, policy rule or firewall rule was overwritten
with a historical snapshot. The existing Route64 VXLAN and production BGP
session were not modified.

## Firewall count reconciliation and limitation

Phase V reported **203 IPv4 + 178 IPv6** rules "byte-equivalent after stripping
counters". Phase VI's H0 baseline and post-cleanup check both used
`iptables-save | grep -c '^-A'` and returned **157 IPv4 + 141 IPv6** and 35
ipsets. Phase V's exact counting command and raw rule sets are not retained in
this repository, so the 203/178 and 157/141 figures cannot be reconciled from
retained evidence.

The difference therefore either predates Phase VI (a different counting method
or production state at Phase V) or reflects a change between the two sessions.
It **cannot be attributed to Phase VI** on the retained evidence. Phase VI's
own pre/post rule counts and ipset count match.

`/config/config.boot` hash identity is not proof of runtime firewall identity.
The counter-inclusive `iptables-save`/`ip6tables-save` hashes changed because
counters changed; a counter-stripped pre/post comparison was not retained.
Exact runtime byte identity is therefore **not established**, and no corrective
production mutation was initiated. The maintainer can reconcile the Phase V
and Phase VI counts from the private raw snapshots if they are retained.

## Outstanding condition

No unresolved condition remains for the owned experimental resources. The
firewall-count reconciliation and exact runtime firewall byte identity are
documented limitations, not claimed passes.
