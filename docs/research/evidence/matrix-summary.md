# Matrix summary

Host: 6.8.0-149-generic; general Linux namespaces (N); not EdgeOS or hardware.
VXLAN ID 6001, dstport 4789, IPv6 overlay in all rows.  `OK` = one-shot ping received a reply;
`FAIL` = no reply.  A FAIL one byte above the path limit is expected; the evidence question is
whether a PTB reached the sender.  VTEP-local probes are from vtep-a to the far endpoint.

| Run | Mode | Underlay | A->B / B->A egress | VXLAN / endpoint MTU | Forwarded A->B | VTEP-local A->B | TCP |
|---|---|---|---:|---:|---|---|---|
| m01 | routed | IPv6 | 1450 / 1500 | 1430 / 1500 | 1332 OK; 1333/1382 FAIL; 1383 PTB 1430 (local VXLAN) | 1332 OK; 1333+ local error 1380 | completed; pmtu 1380, MSS 1308; 0 retransmits with populated state |
| m02 | routed | IPv6 | 1400 / 1500 | 1430 / 1500 | 1282 OK; 1283/1332 FAIL; 1382 PTB 1330 (later probe) | 1282 OK; 1283+ local error 1330 | completed; 51 retransmits |
| m03 | routed | IPv6 | 1350 / 1500 | 1430 / 1500 | 1232 OK; 1233+ FAIL | 1232 OK; 1233+ local error 1280 | completed |
| m04 | routed | IPv6 | 1280 / 1500 | 1430 / 1500 | 1162 OK; 1163+ FAIL silently | 1162 OK; 1163+ FAIL silently | **0 bytes; 14 retransmits** |
| m05 | routed | IPv6 | 1450 / 1500 | 1380 / 1380 | 1332 OK; 1333/1382 local error 1380 | same | completed; 7.2 Gbps |
| m06 | routed | IPv6 | 1450 / 1500 | 1430 / 1500 | 1332 OK; 1382 FAIL (PTB suppressed) | 1332 OK; 1382 FAIL | **0 bytes; 13 retransmits** |
| m07 | bridged | IPv6 | 1450 / 1500 | 1430 / 1430 | 1310/1332 OK; 1382 one-shot FAIL; direct PTB 1380 | 1382 gets PTB 1380 | completed; 5.8 Gbps |
| m08 | bridged | IPv6 | 1450 / 1500 | 1430 / 1430 | 1332 OK; 1382 FAIL (PTB suppressed) | 1332 OK; 1382 FAIL | **0 bytes; 3 retransmits** |
| m09 | routed | IPv4 | 1450 / 1500 | 1450 / 1500 | 1352/1402 OK; 1403 PTB 1450 | same | completed |
| m10 | routed | IPv4 | 1400 / 1500 | 1450 / 1500 | 1302/1352/1402 OK | same | completed; 12 retransmits |
| m11 | routed | IPv6 | 1450 / 1500 | 1430 / 1500 | same as m01; offloads off | same | completed; 1.19 Gbps |
| m12 | routed | IPv6 | recovery 1450 -> 1500 | 1430 / 1500 | reduced FAIL; immediate increase FAIL; after 10 s timer OK | n/a | n/a |
| m13 | routed | IPv6 | change 1500 -> 1450 -> 1500 | 1430 / 1500 | 9.7 GB; 115 retransmits; 6.5 Gbps; route 1450/1380 | n/a | completed after the change |
| m14 | routed | IPv6 | 1450 / 1400 | 1430 / 1500 | 1282 OK; 1332/1382 FAIL both directions (reply path confounded) | same | completed; 23 retransmits |

One-packet lag: at m01 the first oversized probe after the outer PTB (1333) failed without an
inner PTB; in m02 1332 was the first after the exception and failed, while the next probe (1382)
received PTB 1330.  The 1383 PTB in m01 is local VXLAN-MTU enforcement, not an underlay PTB.

Additional traffic probes:

* UDP 1332 (inner 1380, outer 1450), 1450 path: 939 datagrams, 0 lost.
* UDP 1382 (inner 1430, outer 1500), 1450 path: sender reported 3 datagrams, receiver 0.
* IPv4 1500 outer / 1450 transit egress: transit fragments 1444+76 bytes, same ID, offsets 0/1424.

All matrix evidence directories contain `run.env`, `results.tsv`, `state-*.txt` and
`topology.txt`; capture runs also contain bounded pcaps and text dumps.  No pcap or large binary
is committed.  The original m13 directory was a no-op change (1450 -> 1450 -> 1500); the corrected
change evidence is `pmtud-change-1450-02` (1500 -> 1450 -> 1500).
