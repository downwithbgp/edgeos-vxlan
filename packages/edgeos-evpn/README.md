# edgeos-evpn

Optional native EdgeOS 3.0.1 EVPN application for the Ubiquiti EdgeRouter X
(`ER-e50`, Linux `4.14.54-UBNT`, `mipsel`).

The package adds a `protocols evpn` configuration tree, a generation-bound
network-namespace reconciler, a coherent-MGMTd FRR 10.7.1 instance supervisor
and read-only operational commands. It consumes the exact qualified
`edgeos-frr-runtime` and the existing `edgeos-vxlan` package. It does not
replace the EdgeOS routing stack, change static VXLAN configuration or start a
generic FRR service.

**Status:** Phase IX-C implementation. This is not a physical/hardware
qualification and is not a release candidate. The tenant-bridge preservation
gate described below blocks activation until a qualifying hardware record is
installed.

## Supported v1 scope

* IPv6 underlay, IPv6 VTEP address, IPv6 BGP transport.
* Traditional per-VNI VXLAN interfaces and L2VNIs.
* EVPN type 2 (MAC-only and MAC/IP) and type 3 (IMET) with dynamic head-end
  replication.
* Multiple remote VTEPs and an external route reflector.
* Explicit per-VNI RD and import/export RTs.
* One existing EdgeOS tenant bridge per VNI.
* Native FRR MAC Mobility behavior is preserved; complete sequence processing
  and competing-advertisement resolution are not qualified.
* Restart reconstruction from `/config/config.boot`; runtime state is
  ephemeral.

Not implemented: L3VNIs, IRB, type 5, EVPN multihoming, single-VXLAN-device,
VLAN-to-VNI mapping, hardware VXLAN acceleration, IPv4 EVPN, a namespace
firewall, BGP authentication or a replacement vendor routing stack.

## Configuration

```text
protocols {
    evpn evpn0 {
        description "site A"
        vtep {
            underlay-interface eth1
            local-address 2001:db8:10::1/64
            default-gateway 2001:db8:10::254
        }
        bgp {
            local-as 65010
            router-id 10.0.0.1
            neighbor 2001:db8:10::2 {
                remote-as 65010
                route-reflector-client
            }
        }
        vni 5001 {
            mtu 1430
            route-distinguisher 65010:1
            route-target {
                import 65010:5001
                export 65010:5001
            }
            tenant {
                bridge br5001
            }
        }
    }
}
```

`default-gateway` is optional and must be on-link. `router-id` is a 32-bit identifier, not
IPv4 transport. `route-reflector-client` is set only on the route reflector. `tenant bridge`
names an existing `interfaces bridge brN`. The tenant bridge must already exist and its effective
MTU must not exceed the VNI MTU. The reconciler creates `evpn0`, `evpn0-u`, `vb5001`, `vxlan5001`,
`t5001` and `e0t5001`; none of these is configured in `config.boot`. The only
default-namespace objects created are the exact tenant veth host ends. The
EdgeOS bridge and its configured ports remain EdgeOS-owned.

A second `protocols evpn` instance, an IPv4 VTEP/neighbor, an unsupported
underlay kind, an owned VTEP address, a duplicate RD/RT/bridge, an unsafe
derived name, an MTU mismatch or a missing prerequisite is rejected before any
network mutation.

### Two sites

On each router, configure the underlay address, a tenant bridge and one EVPN
instance. Site A uses `local-address 2001:db8:10::1/64`, router-id `10.0.0.1`,
RD `65010:1`, peer `2001:db8:10::2`; site B uses `::2`, `10.0.0.2`, RD
`65010:2`, peer `2001:db8:10::1`. Both use VNI 5001, MTU 1430, RT
`65010:5001` and tenant bridge `br5001`. Tenant hosts use the same
`2001:db8:50::/64` segment.

### Three sites

Use one underlay /64 per site (or a routed underlay with `default-gateway`),
distinct VTEP addresses and RD values, and a full mesh of iBGP peers. Keep the
same VNI and import/export RT on all three sites.

### External route reflector

A VTEP client peers only with the RR. The client does **not** set
`route-reflector-client` for the RR. The RR sets that flag for its clients and
must not create a VXLAN device or advertise a VNI. An RR that is not on-link
requires an explicitly designed underlay next hop; `next-hop-self` and route
maps are not v1 knobs.

## Tenant-bridge preservation gate

The accepted architecture adds an unconfigured EVPN veth host end to an
existing EdgeOS bridge. Whether the vendor bridge reconciliation preserves
that port has not been established off-device. The reconciler refuses to
activate an instance unless this root-owned marker is present and valid:

```text
# /etc/edgeos-evpn/bridge-preservation.qualified
schema=1
platform-profile=er-x-edgeos3.0.1-4.14.54-UBNT-mipsel
evidence-class=H
result=pass
qualified-at=YYYY-MM-DD
record=<hardware evidence record>
```

The marker must be a regular non-symlink file owned by root, mode 0644 (not
group/world writable). The package never creates it. An emulated-engine or
unit-test result does not satisfy the production gate. The gate applies to
activation/start/refresh only; teardown, quiesce, disable, status and package
removal remain available. `show evpn status` reports the gate state.

## Operational commands

```text
show evpn status
show evpn vni [<vni>]
show evpn mac [vni <vni>]
show evpn bgp summary
show evpn routes
show evpn resources
show evpn reconciliation
```

These commands are read-only. They validate the instance and use fixed
instance-scoped FRR queries inside the owned namespace; they do not accept
arbitrary shell or vtysh fragments.

The resource guard attributes CPU to the supervisor, mgmtd/zebra/bgpd, and
the guard itself plus the short-lived helpers it reaps (including the periodic
vtysh query). It records PSS and RSS independently and writes one bounded
decision line naming the actual stop metric, observed value and threshold to
`/etc/edgeos-evpn/evidence/guard-decisions.log` (mode 0640). The guard unit
grants that directory with `ReadWritePaths=`; `ProtectSystem=full` otherwise
makes `/etc` read-only on the target systemd. That file is separate from the
D1 bridge-preservation marker and hardware-qualification evidence. FRR pathspace cleanup requires the product ownership record inside
the pathspace; a foreign resource at an `evpn<N>` path is preserved and
refused.

The instance is resolved from the active configuration without a
configuration session. A configured instance that is starting, disabled,
stopped by the resource guard or degraded is reported with that state and
reason; it is not reported as "not configured". A deleted instance with stale
runtime state is reported as not configured.

## Lifecycle and recovery

* Installation is inert: no namespace, daemon, unit enable or FRR service.
* A configuration commit validates the complete desired state, takes the
  per-instance lock, creates a generation-bound authorization and independent
  watchdog, applies the owned dataplane and starts the instance.
* A remote BGP peer that is down is `degraded`; it does not restart a locally
  healthy instance. A local mgmtd/zebra/bgpd failure is restart-bounded and may
  end in `failed`.
* If a reconciliation crashes or exceeds its deadline, the watchdog restores
  the last-known-good generation or quiesces the owned VXLAN ports. The same
  generation cannot continue after restoration.
* `disable` stops the instance and removes its owned namespace/devices/veths
  while keeping the EdgeOS configuration and tenant bridge.
* Package removal is refused while `protocols evpn` is configured or a live
  EVPN namespace exists. Remove the configuration, commit and save first.
* A runtime upgrade requires: stop the EVPN instance, upgrade/reinstall the
  runtime, then upgrade/refresh the EVPN package. The exact runtime pin is
  intentional.

## Security and limits

The qualified FRR baseline is root inside a dedicated network namespace. The
namespace is a forwarding-state ownership boundary, not a process/filesystem
security sandbox; this package does not claim least privilege. BGP/179 and
VXLAN/4789 are exposed on the underlay segment inside the owned namespace;
there is no BGP authentication, VXLAN authentication or namespace firewall in
v1. Segment and trust the underlay. EdgeOS firewall/HNAT coverage of namespace
and bridge-forwarded traffic is path-dependent and is not a substitute for a
namespace policy.

## Qualification status

Off-device tests cover grammar/validation/generation, mocked EdgeOS API
behavior, authorization/expiry/ownership, and a real privileged Linux
namespace integration against a native reference FRR 10.7.1 build with the
same source and patch baseline. A native namespace result is not EdgeOS
hardware evidence. The packaged MIPS runtime's four-package transaction,
systemd-232 unit execution on the target and physical bridge-port preservation
remain IX-D gates. The package must not be described as physically qualified
or release-ready.
