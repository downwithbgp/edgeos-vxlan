# Physical ER-X EVPN research helpers

These are research scripts, not product tests or CI infrastructure. They create isolated network
namespaces, VXLAN and bridge objects; run them only on a lab host with root/`CAP_NET_ADMIN`. No
production interface, route, firewall rule or Route64 object is touched.

| File | Purpose |
|---|---|
| `h2-capabilities.sh` | Two isolated namespaces, IPv6 veth underlay, VNI 5001, bridges, tenant endpoints, underlay/tenant pings and AF_BRIDGE FDB inspection. Uses documentation addresses only. |
| `netlink-fdb-probe.py` | AF_BRIDGE FDB diagnostic for the `vxr5a` topology: adds a fake remote MAC, dumps/verifies it, and deletes it. Python 2.7; run inside `vxr5a`. |
| `erx-vxlan-capture.py` | AF_PACKET text capture of IPv6 outer VXLAN packets. Python 2.7; run inside the namespace. |

## H2 capability test

```bash
sudo bash test/research/physical-erx/h2-capabilities.sh
# optionally: sudo BRCTL=/sbin/brctl bash test/research/physical-erx/h2-capabilities.sh
```

The script deletes and recreates `vxr5a`/`vxr5b`; it leaves the topology in place at the end. Rerun
it to clean up and recreate. It requires `ip`, `ping`/`ping6` and, for the FDB/bridge cross-check,
`bridge-utils` (`brctl`); if `brctl` is absent it falls back to `ip -f bridge`.

On the ER-X, set `BRCTL=/sbin/brctl` for the cross-check. The target's `ip -d link` VXLAN
attribute decode is unreliable; use `ip link` and `ip -f bridge neigh show dev <dev>`.

## AF_BRIDGE probe

After `h2-capabilities.sh` has left the topology up:

```bash
sudo ip netns exec vxr5a python2 netlink-fdb-probe.py --keep
sudo ip netns exec vxr5a ip -f bridge neigh show dev vx5a   # primary view
sudo ip netns exec vxr5a python2 netlink-fdb-probe.py       # add + delete
```

The probe's raw AF_BRIDGE dump may be empty on the vendor 4.14/old-iproute target; the
`ip -f bridge neigh show dev ...` view and `brctl showmacs` are the reliable state checks. The probe
add/delete operations returned RC=0 on the target and the fake MAC appeared in both the VXLAN self
FDB and the bridge master FDB.

## Packet capture

```bash
sudo ip netns exec <namespace> python2 erx-vxlan-capture.py <underlay-if> <seconds>
```

On the EdgeOS production LAN VLAN macvlan the probe captured 0 packets even while tenant pings were
forwarded; the macvlan does not expose the outer VXLAN frames to AF_PACKET in the namespace. Use a
veth/other interface, or the reference-side `tcpdump` plus ER-X counters/FDB as in the Phase V
record.

Full record: [`docs/research/evpn-physical-erx.md`](../../../docs/research/evpn-physical-erx.md).
Evidence: [`docs/research/evidence/evpn-physical-erx/`](../../../docs/research/evidence/evpn-physical-erx/README.md).
