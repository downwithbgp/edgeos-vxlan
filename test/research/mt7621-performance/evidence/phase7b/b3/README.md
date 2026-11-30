# Phase VII-B B3 evidence: P03 bridge disposition

Status: 2026-11-30 UTC. Branch `research/mt7621-forwarding-performance`; B0
`aa91a0e`, B1 `c18e81c`, B2 `bbf7888`; this P03 record is the next local commit.
Research-only; documentation addressing only; the production MACs in the raw
diag were redacted.

## 1. Controlled test

The Phase VII-A P03 setup left `198.51.100.1/32` and the route
`198.51.100.0/24 dev mv7` on the `mv7` macvlan while `br7` had no IP. The
controlled test moved the address/route to the bridge:

* `br7` bridge, `stp_state 0`, `forward_delay 0`, `vlan_filtering 0`;
* `br7` IP `198.51.100.1/24`;
* `mv7` `198.51.100.1/32` and the `198.51.100.0/24 dev mv7` route removed;
  `mv7` and `veth7` set master `br7`; both up;
* `vxres7b` namespace with `veth7p` `198.51.100.50/24`, `rp_filter=0`;
* the p7a and `vxres7b` pings and the bridge/FDB/neigh state were captured;
* the bridge/veth resources were removed and the `mv7` IP/route restored;
  the p7a -> p7b `203.0.113.2` path was verified at 0% loss.

The reproducible script is [`../../../p03-bridge.sh`](../../../p03-bridge.sh);
run it as `ERX_HOST=ubnt@<router> ./p03-bridge.sh`. It restores the pre-test
state.

## 2. Result

The bridge membership, VLAN filtering and FDB are **not** the cause:

* `mv7` and `veth7` are `master br7`, `state forwarding`; both are VLAN 1
  PVID/Egress Untagged;
* the `veth7p` MAC `ae:ba:7c:85:bd:0d` is learned on `veth7` (`master br7`);
* the `vxres7b` -> `br7` (`198.51.100.1`) ping is **0% loss** (3/3);
* the p7a ARP for `198.51.100.50` resolves to the `veth7p` MAC and is
  `REACHABLE`.

The external p7a ingress/return through the `mv7` macvlan bridge port fails:

* the p7a -> `198.51.100.50` ping is **100% loss** (5/5);
* the `mv7` FDB learns the host MAC and the `mv7` permanent MAC, but **not the
  p7a research MAC** (`3e:d0:6c:e1:7e:b5`, seen in the B1 `firstpkt` capture);
  the bridge therefore cannot forward the p7a return traffic to the correct
  port;
* `mv7` and `veth7` are both `learning on`, so the failure is not a disabled
  learning/FDB configuration; the macvlan port's external source/return path
  is the limitation;
* the `br7`/`veth7` counters show the bridge side traffic (bridge 24/13,
  `veth7` 12/29, `veth7p` 29/12); the `mv7` counters are cumulative and include
  the research/production shared-link background.

The P03 physical-ingress bridge is blocked by the `mv7` macvlan bridge port in
the vendor 4.14 kernel, not by bridge membership, VLAN filtering, FDB,
namespace connectivity, firewall or a host-side L2 shortcut. The veth-only
bridge side is valid; a veth bridge baseline can be used for the software
bridge comparison, with the physical-ingress topology difference stated.

## 3. Restore

The `br7`/`veth7`/`vxres7b` resources were removed; `mv7`
`198.51.100.1/32`, the `198.51.100.0/24 dev mv7` route and `mv7` up were
restored; the p7a -> p7b `203.0.113.2` ping is 0% (3/3). No production
configuration was changed. `p03-before.txt` records the pre-test state;
`p03-p7b-ping.txt` records the restored path.

## 4. Evidence

* `p03-before.txt` - the pre-test `vxres7` addresses/routes.
* `p03-diag.txt` - `br7`/`mv7`/`veth7` state, VLANs, FDB, and the
  `vxres7b` setup; the production MACs are replaced by `<host-mac>` and
  `<prod-mac>`.
* `p03-p7a-ping.txt`, `p03-p7a-neigh.txt` - the p7a 100% loss and its
  `198.51.100.50` neighbor entry.
* `p03-vb-ping.txt` - `vxres7b` -> `br7` 0%.
* `p03-counters.txt` - bridge/veth counters.
* `p03-p7b-ping.txt` - restored p7b path 0%.
* `SHA256SUMS` covers this README, the evidence and the script.

## 5. Remaining B3

The veth-only bridge baseline (two veths, the ER-X bridge/CPU throughput at
64/1400 B), the matched native/VXLAN/veth-bridge comparisons and the per-CPU
distribution remain B3; then B4 (EVPN/multipoint/latency/route generation) and
B5 (profiling/ranking/global HNAT procedure/cleanup/final).
