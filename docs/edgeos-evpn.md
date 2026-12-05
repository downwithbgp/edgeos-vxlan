# edgeos-evpn — native EdgeOS EVPN application

**Status:** Phase IX-C implementation, 2026-11-30. Off-device qualified in the documented scope; not
physically qualified and not release-ready. The implementation record and evidence are in
[`architecture/evpn-implementation.md`](architecture/evpn-implementation.md).
**Supported platform:** Ubiquiti EdgeRouter X (`ER-e50`), EdgeOS 3.0.1 build 5862409, Linux
`4.14.54-UBNT`, `mipsel`.
**Package:** `edgeos-evpn 0.5.3+edgeos3.0.1.e50` (Architecture `all`), depending on the exact
qualified `edgeos-frr-runtime 10.7.1+edgeos3.0.1.e50-1` and the existing
`edgeos-vxlan (= 0.3.1+edgeos3.0.1.e50)`.

## 1. What it does

The package adds a native `protocols evpn` configuration tree, a generation-bound network-namespace
reconciler, a coherent-MGMTd FRR 10.7.1 instance supervisor and read-only operational commands. It
extends an existing EdgeOS tenant bridge over an IPv6 VXLAN/EVPN underlay. EdgeOS continues to own
the default namespace, the tenant bridge, routing and firewall. The EVPN namespace owns only the
macvlan, VNI bridges, VXLAN devices, veths, addresses/routes and generated FRR state it creates.

The package is inert until an EVPN instance is configured and committed. Installation does not
enable a service, create a namespace or start a daemon.

## 2. Supported v1 scope

* IPv6 underlay, IPv6 VTEP address and IPv6 BGP transport.
* Traditional one-VXLAN-device-per-VNI L2VNIs.
* EVPN type 2 MAC-only and MAC/IP, type 3 IMET, dynamic head-end replication.
* Multiple remote VTEPs and an external route reflector.
* Explicit per-VNI RD and import/export RTs.
* One existing EdgeOS tenant bridge per VNI.
* Native FRR MAC Mobility behavior; complete sequence processing and competing-advertisement
  resolution are not qualified.
* Restart reconstruction from `/config/config.boot`; EVPN runtime state is ephemeral.

Not implemented: L3VNI, IRB, type 5, multihoming, single-VXLAN-device, VLAN-to-VNI mapping,
hardware VXLAN acceleration, IPv4 EVPN, a namespace firewall, BGP authentication and replacement of
the vendor routing stack.

## 3. Configuration

The complete grammar and validation rules are in
[`architecture/evpn-configuration-model.md`](architecture/evpn-configuration-model.md). A complete
instance:

```text
configure

set interfaces ethernet eth1 address 2001:db8:10::a/64
set interfaces ethernet eth2 description 'EVPN tenant access'
set interfaces ethernet eth2 mtu 1430

set interfaces bridge br5001 address 2001:db8:50::1/64
set interfaces bridge br5001 mtu 1430
set interfaces ethernet eth2 bridge-group bridge br5001

set protocols evpn evpn0 vtep underlay-interface eth1
set protocols evpn evpn0 vtep local-address 2001:db8:10::1/64
set protocols evpn evpn0 bgp local-as 65010
set protocols evpn evpn0 bgp router-id 10.0.0.1
set protocols evpn evpn0 bgp neighbor 2001:db8:10::2 remote-as 65010

set protocols evpn evpn0 vni 5001 mtu 1430
set protocols evpn evpn0 vni 5001 route-distinguisher 65010:1
set protocols evpn evpn0 vni 5001 route-target import 65010:5001
set protocols evpn evpn0 vni 5001 route-target export 65010:5001
set protocols evpn evpn0 vni 5001 tenant bridge br5001

commit
save
```

The router ID is a 32-bit identifier, not IPv4 reachability. The tenant bridge must already exist and
its effective MTU must not exceed the VNI MTU. The reconciler creates `evpn0`, `evpn0-u`, `vb5001`,
`vxlan5001`, `t5001` and `e0t5001`; none of these belongs in `config.boot`.

A second instance, IPv4 VTEP/neighbor, unsupported underlay kind, owned VTEP address, duplicate
RD/RT/bridge, unsafe derived name, MTU mismatch or missing prerequisite is rejected before any
network mutation.

### Two sites

Site A: VTEP `2001:db8:10::1/64`, router-id `10.0.0.1`, RD `65010:1`, peer `2001:db8:10::2`.
Site B: VTEP `2001:db8:10::2/64`, router-id `10.0.0.2`, RD `65010:2`, peer `2001:db8:10::1`.
Both: VNI 5001, MTU 1430, RT `65010:5001`, tenant bridge `br5001`, tenant prefix
`2001:db8:50::/64`.

### Three sites

Use a distinct underlay /64 or a routed underlay with `default-gateway`, distinct VTEP addresses and
RD values, and either a full iBGP mesh or the external-RR topology. Keep the VNI and RT consistent.

### External route reflector

The VTEP clients peer with the RR and do **not** set `route-reflector-client` for it. The RR sets
that flag for its clients and has no VXLAN device, VNI or tenant bridge. An off-link RR requires an
explicit underlay next-hop design; `next-hop-self`/route maps are not v1 knobs.

## 4. Tenant-bridge preservation gate

The accepted architecture adds an unconfigured EVPN veth host end to an existing EdgeOS bridge. The
vendor bridge-reconciliation preservation behavior is not established off-device. Activation is
blocked unless this root-owned schema-2 record exists and validates:

```text
# /etc/edgeos-evpn/bridge-preservation.qualified
schema=2
platform-profile=er-x-edgeos3.0.1-4.14.54-UBNT-mipsel
firmware-identity=EdgeRouter.ER-e50.v3.0.1.5862409.250924.1407
kernel-identity=4.14.54-UBNT
kernel-build=<uname -v>
bridge-engine-identity=module-sha256=<bridge.ko sha256>;templates-sha256=<vendor bridge template tree sha256>
config-engine-version=vyatta-cfg=<version>;libvyatta-cfg1=<version>;vyatta-cfg-system=<version>
procedure-version=ix-d1-bridge-preservation-v1
evidence-path=/etc/edgeos-evpn/evidence/<record>.txt
evidence-sha256=<sha256 of the evidence file>
evidence-class=H
result=pass
qualified-at=YYYY-MM-DD
record=<human-readable evidence reference>
```

The record and the referenced evidence file must be regular non-symlink files owned by root and not
group/world writable; the evidence file lives under `/etc/edgeos-evpn/evidence`, is size-capped at
64 KiB, and must match `evidence-sha256`. The validator parses the record strictly as data (no shell
sourcing) and rejects schema 1, missing, duplicate, unknown or malformed fields, mismatched live
platform/firmware/kernel/bridge-engine/config-engine identities, unsupported procedures, bad
evidence digests, traversal paths, symlinks and unsafe permissions. Firmware, kernel release and the
bridge-module/`libvyatta-cfg1` baseline are compiled into the product; the remaining identities are
compared with the live `/etc/version`, `uname -r`/`uname -v`, the bridge module and template tree,
and the installed `vyatta-cfg`/`libvyatta-cfg1`/`vyatta-cfg-system` versions.

The package never creates the qualification record or evidence file; `postinst` creates only the
empty evidence directory. `postrm purge` removes the gate record but preserves the evidence
directory. The marker is a data-only qualification record, not cryptographic attestation. Test-only
identity fixtures are guarded by `EVPN_TEST_MODE`; production does not honor path/profile overrides.
Teardown, quiesce, disable, status and removal remain available. `show evpn status` reports the gate
state and reason. This gate is a blocking IX-D1 qualification item.

## 5. Operational commands

```text
show evpn status
show evpn vni [<vni>]
show evpn mac [vni <vni>]
show evpn bgp summary
show evpn routes
show evpn resources
show evpn reconciliation
```

All are read-only, instance-scoped and use fixed queries inside the owned namespace. They do not
accept arbitrary shell or vtysh fragments. `status` reports the runtime/gate state; `resources` and
`reconciliation` expose the guard sample, readiness and recent diagnostics.

`verify` re-reads the existing desired and generation records without the
configuration API, takes no lock and writes no state. An instance with no
state, desired or runtime record reports `observed=absent` and exits 0; use
`status` (`configured=`) to distinguish "configured but not yet applied".

## 6. Lifecycle

* **First commit:** validate; lock; create a generation-bound authorization and watchdog; create the
  namespace, macvlan, VNI devices/veths; generate and validate FRR configuration; start the
  instance; verify; record last-known-good.
* **Update:** reapply is idempotent and repairs missing owned objects. VNI add/remove is per-VNI;
  MTU/tenant changes are in place; neighbor/RD/RT/ASN changes restart bgpd only; VTEP/underlay
  identity changes rebuild the owned transport. No hitless claim.
* **Remote peer down:** `degraded`, not a local failure; no restart loop.
* **Local daemon failure:** bounded restart; restart-limit exhaustion moves the instance to
  `failed`; the guard may quiesce owned VXLAN ports and attempt a bounded last-good restore.
* **Crash/expiry:** the independent watchdog restores last-known-good or quiesces, revokes the
  generation and cannot apply new configuration.
* **Disable:** stop the instance, remove owned namespace/devices/veths; keep EdgeOS configuration
  and the tenant bridge.
* **Removal:** refused while `protocols evpn` is configured or a live EVPN namespace exists. Delete
  the tree, commit and save first. Removing the runtime is refused while the EVPN package depends on
  it.
* **Runtime upgrade:** stop EVPN, upgrade/reinstall the runtime, then upgrade/refresh EVPN. The exact
  runtime pin is intentional.

## 7. Security and limitations

The qualified FRR baseline is root inside a dedicated network namespace. The namespace is a
forwarding-state ownership boundary, not a process/filesystem sandbox; no least-privilege claim is
made. BGP/179 and VXLAN/4789 are exposed on the underlay inside the owned namespace; there is no BGP
authentication, VXLAN authentication or namespace firewall in v1. VTY is a private Unix socket; no
TCP VTY. Generated config is 0440 and state directories 0750. A root operator can enter the namespace
directly. EdgeOS firewall/HNAT coverage of namespace and bridge-forwarded traffic is path-dependent;
segment and trust the underlay/tenant, or filter externally. The dedicated-user/capability variant
remains an IX-D gate.

## 8. Qualification status

Off-device: 598 checks (447 unchanged static + 151 EVPN); two byte-identical clean package builds;
two-site and three-site/external-RR native-reference integration with EVPN type 2/3 and tenant IPv6
forwarding. The native reference is `N6-R` evidence with a test double, not the packaged MIPS
runtime and not hardware. Packaged-MIPS dataplane, target dpkg/systemd execution, bridge-port
preservation, reboot, physical resource thresholds and upgrade/downgrade remain IX-D gates. See
[`architecture/evpn-implementation.md`](architecture/evpn-implementation.md) and
[`research/evidence/evpn-product/`](research/evidence/evpn-product/).

**Pre-integration blocker resolved:** the two-VNI reference lab now passes
individual VNI-5002 removal with VNI 5001 retained and forwarding, idempotent
reapply and reintroduction in three independent fresh environments. The
last-known-good generation/prerequisite, namespace-recovery and lock defects
are corrected; see
[`multi-vni-isolation.txt`](research/evidence/evpn-product/multi-vni-isolation.txt)
and
[`fault-injection-matrix.txt`](research/evidence/evpn-product/fault-injection-matrix.txt).

The units pass a static `systemd-analyze verify` on the fixed files; the
remaining messages are the expected missing executable paths in an uninstalled
source tree. Actual systemd-232 execution, EdgeOS boot reconstruction and the
four-package target transaction remain IX-D gates.

The final 0.5.3 regression: 598 checks PASS; two-site 19/19; three-site/RR
31/31; runtime-hold 16/16; fault matrix 23/23; multi-VNI 42/42 (three
independent fresh environments, including individual VNI removal, idempotent
reapply and reintroduction); namespace recovery 4/4 (three environments). The
0.5.3 package is `30d18a00…`; the final local candidate is
`IXD-CAND-20261201-02`.
