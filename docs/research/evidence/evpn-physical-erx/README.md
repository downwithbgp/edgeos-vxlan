# Evidence index — physical ER-X IPv6 EVPN (Phase V)

**Provenance:** base `4656e29c3bc91be4edb85183277f61660b428d35`; branch
`research/physical-erx-evpn`; 2026-11-29; FRR 10.7.1 commit
`f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`; EdgeOS 3.0.1 build 5862409; Linux
`4.14.54-UBNT`; reference FRR 10.7.1 in `evpn-frr-lab:10.7.1`.

**Evidence classes:** H physical ER-X; N general Linux namespace; A off-device automated; I source.
**Qualification level:** A (IPv6 dataplane over dual-stack infrastructure) with IPv4 management
(SSH); this is not Level C or D. **Scope:** one physical ER-X, one reference VTEP and one L2VNI;
both VTEPs run FRR 10.7.1, not independent protocol implementations.

## Contents

| File | Contents |
|---|---|
| `baseline.txt` | H0 identity, ABI, resources, production-state summary and config backup |
| `deployment.txt` | H1/H1b archive/build identities, ELF/loader execution and chroot runtime |
| `h2-capabilities.txt` | Namespace, veth, bridge, VXLAN, AF_BRIDGE and macvlan capabilities |
| `h3-daemons.txt` | Native zebra/bgpd/vtysh, ZAPI, VNI/type 3, no-MGMTd loop and clean shutdown |
| `h4-evpn.txt` | IPv6 BGP EVPN session, type 2/3 and MAC/IP, RT/next hop, withdrawal/recovery |
| `h5-fdb.txt` | FRR-programmed vendor-kernel FDB and decoded netlink evidence |
| `h5b-forwarding.txt` | Physical IPv6 VXLAN forwarding classes, captures and causal chain |
| `h6-resources.txt` | Physical memory/CPU/storage measurements and stop thresholds |
| `h7-cleanup.txt` | Cleanup and production-restoration verification |

## Sanitization and privacy

* The production LAN `/64` is written `PREFIX`; the experimental VTEPs are `PREFIX::5e01` (ER-X)
  and `PREFIX::5e02` (reference).
* Tenant addresses use `2001:db8:50::/64`; the tenant IPv4 test uses `192.0.2.0/24`.
* The device serial and interface MACs, the production BGP peer addresses, and all Route64
  endpoint/prefix/table identifiers are withheld.
* Raw `/config/config.boot`, production routing/firewall/BGP captures and raw packet captures are
  retained privately off-repository and are not included here.

## Known limitations

The no-MGMTd build has a persistent northbound notification loop on this target and is explicitly
unsuitable for unbounded operation; all daemon runs were bounded with tmpfs logs, independent
watchdogs and memory limits. The RSS/PSS are no-MGMTd only and are not a complete MGMTd-enabled
resource qualification; the 192 MB per-daemon cap is containment, not an aggregate budget. The
mgmtd `mgmt_msg_hdr` SIGBUS remains an explicit engineering blocker. VXLAN/bridge interfaces were
created as experimental scaffolding; FRR programmed the remote/flood FDB. The MAC/IP NLRI used an
explicitly identified diagnostic SVI/static-neighbor input, not a manual remote FDB entry. The
target has no tcpdump/strace/tc/ethtool; AF_PACKET on the production LAN VLAN macvlan captured 0
outer VXLAN frames. See the main record at
[`../../evpn-physical-erx.md`](../../evpn-physical-erx.md).
