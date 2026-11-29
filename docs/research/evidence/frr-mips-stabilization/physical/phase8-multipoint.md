# Physical multipoint IPv6 EVPN, withdrawal and mobility

Date: 2026-11-29. Corrected MGMTd build on the ER-X, two reference VTEPs
(`PREFIX::5e12`, `PREFIX::5e13`), VNI 5001, tenant `2001:db8:60::/64`.
Raw logs are sanitized in `phase8/`; `PREFIX` is the production LAN `/64`.

## Multipoint control and dataplane

| Check | Result |
|---|---|
| ER-X BGP neighbors | 2, both Established (3 prefixes each way) |
| `show evpn vni 5001` remote VTEPs | 2 (`::5e12`, `::5e13`, `flood: HER`) |
| EVPN MACs | 3 (1 local, 2 remote) |
| All-zero VXLAN FDB entries | 2 (one per remote VTEP) |
| Tenant ICMPv6, ER-X → A / B | 3/3 and 3/3, 0% loss |
| Tenant ICMPv6, A / B → ER-X | 3/3 and 3/3, 0% loss |
| BUM multicast `ff02::1` capture | 42 packets on A, 42 on B; each saw the ER-X → its own VTEP VXLAN copy |
| Unknown-unicast ARP (`192.0.2.99`) | inner ARP request captured on both A and B |
| Broadcast UDP (`192.0.2.255:9998`) | inner UDP datagram captured on both A and B |
| IPv4 known unicast (`192.0.2.2`, `.3`) | 3/3 each |
| TCP | HTTP GET over VXLAN, `HTTP/1.0 200 OK` |
| UDP | echo over VXLAN, `hello-udp` |

No remote FDB entry was installed manually. The MAC/IP association used the
identified local diagnostic SVI plus static-neighbor input, as in Phase V.

## Individual VTEP withdrawal

Stopping reference B's bgpd produced: B neighbor Active with 0 prefixes;
VNI 5001 reduced to one remote VTEP (`::5e12`); MACs reduced to 2; one
all-zero flood entry; A forwarding 3/3; B forwarding 0/2 (100% loss). Restarting
B restored both neighbors (3 prefixes each), both remote VTEPs and B
forwarding 3/3.

## MAC mobility

A dedicated `02:00:00:00:60:99` endpoint moved from reference A to reference
B. Two variants were exercised:

1. **Withdraw then advertise:** A's mobile port and neighbor were removed,
   then B's were activated. The ER-X changed the remote FDB destination to B,
   removed A's stale route/VTEP state, and a continuous tenant ping completed
   150 packets with 149 replies and 0% reported loss.
2. **Duplicate detection:** A and B advertised the same MAC/IP simultaneously.
   Both routes carried sequence 0; the ER-X selected A while both were
   present and moved to B after A was withdrawn. Forwarding remained 5/5.

**Limitation:** FRR did not originate a MAC Mobility extended community in
either variant (`Seq #'s 0/0`; the route's extended communities were
`RT:65010:5001 ET:8` only). Remote route selection, FDB replacement, stale
state removal and forwarding recovery were observed, but the MAC Mobility
extended-community origination result is **not claimed**. This is a
reference-FRR behavior/limitation for the tested local-MAC move, not a
failure to move or forward traffic.
