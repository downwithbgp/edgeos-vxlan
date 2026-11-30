# MT7621 / ER-X forwarding-performance research helpers

Research-only helpers for the Phase VII physical forwarding characterisation. They are not
product code and are not run by CI.

## Topology

```
host A namespace (p7a) ──┐
                         ├─ HOST_IF macvlan ── ER-X LAN SVI macvlan (vxres7)
host B namespace (p7b) ──┘
```

* Host A: `198.51.100.2/24`, `2001:db8:7a::2/64`, default via the ER-X.
* Host B: `203.0.113.2/24`, `2001:db8:7b::2/64`, default via the ER-X.
* ER-X research namespace: `198.51.100.1/32` and `203.0.113.1/32` on `mv7`, with explicit
  `198.51.100.0/24` and `203.0.113.0/24` routes; `2001:db8:7a::1/128` and
  `2001:db8:7b::1/128`, with explicit `/64` routes.
* The ER-X routes between the two documentation subnets. The traffic shares the production
  LAN VLAN and its physical link; the experimental IP addressing is documentation-only.

The ER-X LAN SVI name and the host interface are environment-specific and are passed as
environment variables. No production address is stored in this directory.

## HNAT boundary (important)

The production HNAT (`/proc/mt7621/hw_nat=1`, `show ubnt offload` reports the HWNAT module
loaded) offloads eligible TCP/UDP flows in hardware after the bind threshold and can hairpin
them back out the same switch port. In that case the research namespace's `mv7` counter sees
only the first packets; the physical port (`eth1`) counters and the host counters see the
whole flow, while the ER-X CPU stays low.

Use all of the following before calling a result "software forwarding":

1. `mv7` RX/TX counters increase by approximately the offered packet count.
2. The ER-X CPU/softirq shows the expected per-packet cost.
3. A capture on the ER-X physical port and on `mv7` shows the flow in both places.
4. A negative control (removing the ER-X route) fails the flow.

ICMP floods traverse the namespace software path in the current firmware; normal TCP/UDP
flows are HNAT-eligible. IP-option and IPv6 extension-header traffic is not eligible in the
vendor parser and can be used to force the software path.

## Safety

* Only the research namespaces are created or removed; the production default namespace is
  not reconfigured.
* The production LAN link is shared. Use the bounded test policy in
  `docs/research/mt7621-forwarding-performance.md` and monitor management connectivity.
* `hwnat` is a global production setting. Do not change it without separate authorization.

## Usage

```bash
sudo ERX_HOST=ubnt@<router> HOST_IF=<host-nic> ERX_PARENT=<erx-lan-svi> ./topology.sh up
ERX_HOST=ubnt@<router> ./monitor.sh start
sudo ip netns exec p7a iperf3 -c 203.0.113.2 -t 10
ERX_HOST=ubnt@<router> ./monitor.sh stop
ERX_HOST=ubnt@<router> ./monitor.sh fetch > /tmp/erx-monitor.txt
sudo ERX_HOST=ubnt@<router> HOST_IF=<host-nic> ERX_PARENT=<erx-lan-svi> ./topology.sh down
```

`measure.sh` wraps one iperf3 case, records the JSON, the ER-X monitor and the `mv7`/`eth1`
counter deltas, and appends a row to `results.csv`.
