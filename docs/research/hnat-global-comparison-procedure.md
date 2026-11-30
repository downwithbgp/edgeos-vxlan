# Global HNAT comparison: proposed maintenance-window procedure

**Status:** prepared 2026-11-30, **not executed**. This is a separate
deliverable for maintainer authorization. It changes a global production
acceleration setting and requires a maintenance window.
**Target:** EdgeRouter X (`ER-e50`), EdgeOS 3.0.1, Linux `4.14.54-UBNT`.
**Branch:** `research/mt7621-forwarding-performance`.

## 1. Current acceleration configuration (captured 2026-11-30)

Captured read-only before cleanup:

```
set system offload hwnat enable
set system offload ipsec enable

$ show ubnt offload
IPSec offload module: loaded
HWNAT offload module: loaded
Traffic Analysis: export enabled, dpi enabled (version 1.564)

/proc/mt7621/hw_nat = 1
nf_conntrack_count = 813 / 262144
/config/config.boot SHA-256 = 92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd
```

The `hw_nat` feature is built into the vendor networking image; it is not a
separate `/proc/modules` entry. The B0/B1 evidence showed the HNAT binds
eligible IPv4/IPv6 TCP/UDP flows after the vendor threshold and can bypass a
namespace's software forwarding path. The H0 production baseline was
config `92aaf640…`, normalized firewall IPv4 `8a2d926…`/IPv6 `a792dff…`,
157/141 `-A` rules, 35 ipsets, one Established production BGP session.

## 2. Proposed commands (do not execute before authorization)

Exact EdgeOS CLI sequence:

```
configure
set system offload hwnat disable
commit
save
exit
show ubnt offload
cat /proc/mt7621/hw_nat
```

Expected: `show ubnt offload` reports the HWNAT module not loaded/disabled and
`/proc/mt7621/hw_nat` reads `0`. The `ipsec` offload line is not changed.

## 3. Commit, module reload or reboot

The `commit` applies the `system offload hwnat` configuration and the vendor
offload service reconfigures the HWNAT path. No reboot or manual module
reload is expected, but this is **not** assumed: if `commit` returns cleanly
and `show ubnt offload`/`hw_nat` still show acceleration, stop and report.
A reboot is explicitly outside this authorization and must not be used to
make the setting apply.

## 4. Effects on production and the research topology

* All eligible production IPv4 and IPv6 TCP/UDP routed flows move from the
  hardware flow to the Linux software path. Production throughput falls and
  per-CPU/softirq load rises; the B2 software path was ~27k pps at 64 B and
  20k pps at 1400 B, far below the HNAT transit rates.
* Production BGP and Route64 control traffic is low-rate and remains
  reachable, but the production CPU/management risk must be watched.
* Management SSH must be verified before, during and after the change; a
  CPU-saturated software path can delay or drop the management session.
* The research namespace (`vxres7`/`p7a`/`p7b`) is not needed to apply the
  setting, but a controlled transit comparison needs it re-staged from the
  B1/B4 helpers after the change.
* The `system offload ipsec` line, the production firewall, routes, BGP,
  Route64, interfaces and unrelated namespaces are not to be changed.

## 5. Rollback and exact restoration

The safe rollback is the targeted inverse, not a blind full-config restore:

```
configure
set system offload hwnat enable
commit
save
exit
show ubnt offload
cat /proc/mt7621/hw_nat
```

The prior value was `set system offload hwnat enable`; restoring that line
preserves any unrelated legitimate production changes made since the
maintenance window. A full `/config/config.boot` backup is for reference and
drift detection only. If a full restore is unavoidable, take a fresh backup
immediately before the window, diff the running/committed configuration, and
restore only the `system offload hwnat` node; do not load an older whole
config over newer changes.

## 6. Post-restoration verification

Required, in order:

1. `show ubnt offload` reports IPSec and HWNAT loaded; `/proc/mt7621/hw_nat`
   reads `1`.
2. `/config/config.boot` SHA-256 is the pre-window value (or the expected
   value after unrelated legitimate changes); the `system offload hwnat`
   line is `enable`.
3. Normalized firewall: `iptables-save | grep '^-A' | sha256sum` equals the
   B0 `8a2d926…` value; `ip6tables-save | grep '^-A' | sha256sum` equals
   `a792dff…`; 157/141 `-A` rules and 35 ipsets.
4. Production BGP: the original neighbor count and Established session are
   restored; Route64 state is unchanged; the production routes/interfaces
   are present.
5. `MemAvailable`, NAND free and conntrack count are back to the pre-window
   range; no experimental namespace, process or link remains.
6. Management SSH works; a production ping/health check passes.

## 7. Proposed test topology and matrix

Re-stage the B1/B4 physical transit: host `p7a`/`p7b` macvlans on the LAN
VLAN, ER-X `vxres7` as the routed transit, and the B4 EVPN VNI/bridge/tenant
for the encapsulated comparison. Keep the production configuration and
firewall unchanged apart from the HNAT node.

| Axis | Values |
|---|---|
| HNAT | enabled (current) / disabled (proposed) |
| Family/protocol | IPv4 TCP, IPv4 UDP, IPv6 TCP, IPv6 UDP |
| Payload | 64, 512, 1400 B; TCP 1 and 4 flows |
| Offered load | bounded ramp around the software/HNAT onset; 10 s per case |
| Paths | routed p7a–ER-X–p7b transit; static VXLAN; EVPN VXLAN |
| Measurement | iperf3 JSON, `mv7`/`eth1`/`switch0.65` counters, `eth1` `tc`/`ethtool`, per-CPU `/proc/stat`, NET_RX/NET_TX, softnet drops/time_squeeze, FRR CPU |
| Controls | HNAT-enabled first-packet split; HNAT-disabled full software path; before/after route and firewall negative controls |

Stop conditions: management SSH loss, production BGP/Route64 loss, production
health failure, `MemAvailable` below 40 MiB, NAND free below 50 MiB, sustained
CPU above 50% for 60 s, or any kernel error. The window is bounded; the
rollback is executed immediately on a stop condition.

## 8. Authorization

This procedure is **not authorized or executed** by the Phase VII-B research
scope. The maintainer must approve this concrete command sequence and window
before it is run. No global HNAT change was made in Phase VII-B.
