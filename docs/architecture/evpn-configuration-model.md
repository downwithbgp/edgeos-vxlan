# EVPN configuration model

**Status:** implemented Phase IX-C configuration model, 2026-11-30.
**Implementation status:** implemented in `packages/edgeos-evpn` and off-device qualified in the
scope recorded in [`evpn-implementation.md`](evpn-implementation.md). The grammar below is the
implemented v1 schema. The generated FRR mapping was clarified by actual FRR 10.7.1 behavior:
`update-source` uses the VTEP interface (`evpn0-u`), and an empty IPv6 unicast AF with neighbor
activation is generated for peer keepalive initialization; `bgpd -C` has a known assertion fallback
recorded in the implementation record.
**Scope:** native EdgeOS configuration grammar, validation rules, generated FRR configuration,
operational commands and four complete examples. Package and lifecycle decisions are in
[`ADR-native-evpn-integration.md`](ADR-native-evpn-integration.md) and
[`evpn-lifecycle.md`](evpn-lifecycle.md).

## 1. Design rules

1. **Additive, not a replacement.** EVPN uses a new top-level `protocols evpn` tree. The existing
   `interfaces vxlan` tree, static VXLAN helpers and EdgeOS `protocols bgp` tree are unchanged.
2. **No collision with the EdgeOS routing stack.** `protocols bgp` belongs to the EdgeOS
   Quagga-family stack. The private FRR runtime's BGP configuration is generated from
   `protocols evpn`; it is not written into `protocols bgp`.
3. **IPv6-first, explicitly v1-limited.** VTEP addresses, BGP transport and neighbors are IPv6 in
   v1. The overlay can carry IPv4, IPv6, both or non-IP Ethertypes. The BGP router ID is a 32-bit
   identifier, not an IPv4 transport requirement.
4. **Explicit policy, no hidden auto-derivation.** The RD and import/export RTs are configured per
   VNI. v1 does not rely on FRR's ASN:VNI auto-derived RD/RT.
5. **No inactive knobs.** Every leaf below is used by the v1 reconciler or the generated FRR
   configuration. L3VNI, IRB, type 5, multihoming, SVD, IPv4 EVPN and hardware offload are not
   represented by placeholder leaves. MAC Mobility is native FRR behavior: v1 adds no
   sequence-control knob, and complete sequence processing/competing-advertisement resolution is
   unqualified.
6. **The schema can grow without breaking v1.** Future features add child nodes or widen address
   leaf types; existing v1 keys remain valid.
7. **The EdgeOS bridge is the tenant boundary.** The EVPN tree names an existing tenant bridge; it
   does not create it, address it, modify its ports or map VLANs to VNIs.

## 2. Proposed configuration tree

```text
protocols {
    evpn <instance> {
        description <text>
        disable

        vtep {
            underlay-interface <ifname>
            local-address <ipv6net>
            default-gateway <ipv6>
        }

        bgp {
            local-as <1-4294967294>
            router-id <a.b.c.d>

            neighbor <ipv6> {
                remote-as <1-4294967294>
                route-reflector-client
                description <text>
            }
        }

        vni <1-16777215> {
            mtu <1280-8024>
            route-distinguisher <asn:nn|ipv4:nn>

            route-target {
                import <target>
                export <target>
            }

            tenant {
                bridge <brN>
            }
        }
    }
}
```

### 2.1 Node semantics

| Node | Type / range | Required | Default | Meaning |
|---|---|---|---|---|
| `evpn <instance>` | tag `evpn[0-9]+` | yes, one in v1 | — | EVPN instance identity; used in namespace, unit, path and device names. |
| `description` | text | no | empty | Operator description; no protocol effect. |
| `disable` | empty | no | enabled | Administrative disable. Stops the instance and removes its owned namespace/devices; configuration remains. |
| `vtep underlay-interface` | interface name | yes | — | Existing EdgeOS interface used as the L2 parent for the EVPN macvlan. Must not be a bridge, VXLAN or veth. |
| `vtep local-address` | `ipv6net` | yes | — | Global IPv6 VTEP address assigned to the macvlan inside the namespace. `/64` is the normal segment; `/127` needs a stated reason; `/128` needs a default gateway or an on-link route. |
| `vtep default-gateway` | `ipv6` | no | none | Optional global IPv6 next hop for off-link VTEP/BGP peers. Required operationally when the underlay peers are not on-link. |
| `bgp local-as` | u32 `1-4294967294` | yes | — | Local BGP ASN. Four-byte ASNs are accepted. |
| `bgp router-id` | IPv4-format identifier | yes | — | 32-bit BGP identifier. It must be non-zero; it is **not** an IPv4 reachability requirement and no IPv4 address is configured. |
| `bgp neighbor <ipv6>` | global IPv6 tag | at least one | — | BGP peer address. Link-local, multicast, loopback and unspecified addresses are rejected. |
| `neighbor remote-as` | u32 `1-4294967294` | yes | — | Peer ASN. |
| `neighbor route-reflector-client` | empty | no | absent | Local instance reflects to this peer. Set only when this router is the route reflector; a client does not set it for its RR. |
| `neighbor description` | text | no | empty | Operator description; no protocol effect. |
| `vni <vni>` | u32 `1-16777215` | at least one | — | L2VNI. One traditional VXLAN device and one namespace bridge are derived per VNI. |
| `vni mtu` | u32 `1280-8024` | no | `1430` | Inner IP MTU for the VXLAN and namespace bridge. The IPv6 minimum is enforced; the platform maximum is checked. |
| `vni route-distinguisher` | `ASN:NN` or `IPv4:NN` | yes | — | Explicit RD. Must be unique within the instance. |
| `route-target import` | repeatable RT | at least one | — | Import RT list. |
| `route-target export` | repeatable RT | at least one | — | Export RT list. |
| `tenant bridge` | `br[0-9]+` | yes per VNI | — | Existing EdgeOS bridge that provides the tenant L2 segment and tenant Layer 3. |

### 2.2 Naming and derivation

| Derived object | Rule | Example for `evpn0`, VNI `5001` |
|---|---|---|
| Network namespace | `evpn<instance-suffix>` | `evpn0` |
| Underlay macvlan | `evpn<instance-suffix>-u` | `evpn0-u` |
| VNI bridge (namespace) | `vb<vni>` | `vb5001` |
| VXLAN device (namespace) | `vxlan<vni>` | `vxlan5001` |
| Tenant veth, namespace end | `t<vni>` | `t5001` |
| Tenant veth, EdgeOS end | `e<instance-suffix>t<vni>` | `e0t5001` |
| FRR runtime directory | `/run/edgeos-frr/<instance>` | `/run/edgeos-frr/evpn0` |
| EVPN state directory | `/run/edgeos-evpn/<instance>` | `/run/edgeos-evpn/evpn0` |
| Generated FRR config | `/run/edgeos-evpn/<instance>/frr/` | `/run/edgeos-evpn/evpn0/frr/` |

The reconciler derives the names and rejects a configuration whose derived name exceeds the Linux
interface-name limit (15 bytes). It does not accept arbitrary VXLAN, bridge, namespace or veth
names. This is an ownership control, not a stylistic choice. The namespace bridge `vb<VNI>` is
distinct from the EdgeOS tenant bridge `br<N>`; they live in different namespaces and have different
owners.

### 2.3 Why `protocols evpn` and not `protocols bgp`

EdgeOS already has a `protocols bgp` tree for its Quagga-family `bgpd`, which talks to NSM. The EVPN
product runs a different `bgpd` and `zebra` inside a separate namespace. Reusing
`protocols bgp` would:

* imply that the EdgeOS routing daemon owns the EVPN session;
* mix two routing stacks in one configuration tree;
* make it ambiguous which component owns neighbors, routes and FDB state;
* break the static product's isolation and the private runtime's reusability.

`protocols evpn` is a separate application tree. It generates private FRR configuration; it does not
write to `protocols bgp`. This follows the EdgeOS convention of a protocol-specific top-level tree
while preserving the existing routing stack.

## 3. Validation model

Validation is layered. The template layer rejects malformed input before any commit action; the
reconciler re-validates the complete desired state before any mutation; the generated FRR
configuration is checked by the runtime before daemons start.

### 3.1 Template-level checks

| Check | Rule | Failure behaviour |
|---|---|---|
| Instance name | `^evpn[0-9]+$`; exactly one instance in v1 | Commit rejected before the end handler. |
| Required VTEP leaves | `underlay-interface`, `local-address` | Commit rejected. |
| Required BGP leaves | `local-as`, `router-id`, at least one `neighbor` with `remote-as` | Commit rejected. |
| Required VNI leaves | at least one `vni`; each has `route-distinguisher`, at least one import RT, at least one export RT, and `tenant bridge` | Commit rejected. |
| Address families | VTEP and neighbor addresses are IPv6; overlay is independent | Commit rejected for an IPv4 VTEP/neighbor in v1. |
| RD/RT syntax | `ASN:NN` or `IPv4:NN`, no whitespace; RT may be repeated | Commit rejected. |
| VNI range | `1-16777215` | Commit rejected. |
| MTU range | `1280-8024` and not above the platform maximum | Commit rejected. |
| Bridge name | `^br[0-9]+$` and present under `interfaces bridge` | Commit rejected. |
| Router ID | Non-zero dotted quad; identifier only | Commit rejected for `0.0.0.0`. |

### 3.2 Reconciler-level checks

These checks run before creating a namespace or device. They are fail-closed: a missing or
ambiguous prerequisite aborts the operation without modifying live state.

| Check | Rule |
|---|---|
| Instance count | Exactly one `protocols evpn` instance; more than one is unsupported in v1. |
| Underlay parent exists | `ip link show dev <parent>` succeeds; the JSON link kind is a physical/device or VLAN, not `bridge`, `vxlan`, `veth` or `macvlan`. |
| Underlay parent not a bridge port | The parent's own master/link state is not a bridge port; EVPN must not steal a bridge member. A VLAN SVI whose lower device is a bridge is not rejected solely because the lower device is a bridge; IX-C validates the target's `switch0.<vlan>` form. |
| VTEP address unowned | The exact local address is not present in the default namespace; no duplicate address/route conflict. |
| VTEP address class | Global unicast; no link-local, multicast, loopback, unspecified or IPv4-mapped address. |
| Prefix length | `/64` normal; `/127` allowed only with a documented reason; `/128` requires a default gateway or on-link route. |
| Gateway on-link | If configured, the gateway is reachable through the macvlan's connected route; otherwise the kernel route installation fails closed. |
| Neighbor addresses | Global IPv6, unique, not the local VTEP, not multicast/loopback/unspecified. |
| Tenant bridge exists | `interfaces bridge <brN>` exists in the working configuration and the bridge is not the underlay parent. |
| Tenant bridge MTU | The tenant bridge's effective MTU is not greater than the VNI MTU; tenant access ports/SVIs are sized accordingly. |
| Tenant bridge port preservation | The EVPN veth host end remains attached across EdgeOS bridge reconciliation, including adding/removing another member and changing a bridge address. This is an IX-C implementation gate; an unverified result is not a pass and blocks IX-C. |
| VNI uniqueness | VNIs are unique; RDs are unique; the VXLAN/bridge names do not collide with an owned object of a different generation. |
| MTU | `mtu <= ubnt-hal getMtu`; the underlay path can carry the outer packet size. |
| Ownership inventory | Within the EVPN namespace, any existing object with a derived name is either owned by this instance/generation or the operation aborts. The EdgeOS tenant bridge in the default namespace is a different object and is not an ownership candidate. The reconciler never adopts an unknown device. |
| Namespace identity | An existing namespace is accepted only if its ownership record matches this instance; otherwise abort. |

### 3.3 Generated FRR configuration checks

Before starting daemons, the reconciler validates the generated files with the runtime's config
parser (`bgpd -C`, `zebra -C`, `mgmtd -C` or the product equivalent) and rejects an empty,
unparseable or stale generation. A failed parse leaves the previous generation or a stopped service;
it does not start a partially configured daemon.

## 4. Generated FRR configuration

The exact daemon flags, logging destination and pathspace syntax are IX-B/IX-C gates. The
configuration content is determined by the schema; the following is the intended mapping.

### 4.1 `bgpd.conf`

For `evpn0`, AS 65010, router ID 10.0.0.1, VTEP `2001:db8:10::1`, neighbor
`2001:db8:10::2`, VNI 5001:

```text
frr version 10.7.1
frr defaults traditional
hostname evpn0
!
router bgp 65010
 bgp router-id 10.0.0.1
 no bgp default ipv4-unicast
 no bgp ebgp-requires-policy
 bgp log-neighbor-changes
 neighbor 2001:db8:10::2 remote-as 65010
 neighbor 2001:db8:10::2 update-source evpn0-u
 !
 address-family ipv6 unicast
  neighbor 2001:db8:10::2 activate
 exit-address-family
 !
 address-family l2vpn evpn
  advertise-all-vni
  neighbor 2001:db8:10::2 activate
  vni 5001
   rd 65010:5001
   route-target import 65010:5001
   route-target export 65010:5001
  exit-vni
 exit-address-family
!
```

Mapping rules:

| EdgeOS input | FRR output | Notes |
|---|---|---|
| `bgp local-as` | `router bgp <asn>` | Four-byte ASNs preserved. |
| `bgp router-id` | `bgp router-id <id>` | Identifier only; no IPv4 transport. |
| `bgp neighbor <addr> remote-as` | `neighbor <addr> remote-as <asn>` | Neighbor address is global IPv6. |
| `bgp neighbor <addr> route-reflector-client` | `neighbor <addr> route-reflector-client` under the EVPN address family | Set only when the local instance is the RR. |
| `vtep local-address` | `neighbor <addr> update-source evpn0-u` | The VTEP macvlan carries only the local VTEP address, so the interface form selects it. This is the qualified research form; the IPv6-literal form triggered an FRR 10.7.1 assertion. |
| `vni <vni>` | `vni <vni>` block | The reconciler creates the VXLAN device; FRR discovers it through zebra. |
| `route-distinguisher` | `rd <value>` | Explicit; no ASN:VNI auto-derivation. |
| `route-target import/export` | repeatable `route-target import/export <value>` | Multi-value leaves. |
| — | `advertise-all-vni` | Bounded by the VNIs the reconciler created in the namespace. |
| — | `no bgp default ipv4-unicast` | No IPv4 unicast AF is configured. |
| — | `no bgp ebgp-requires-policy` | v1 has no BGP import/export policy engine. This is a documented limitation, not a recommendation. |
| — | `bgp log-neighbor-changes` | Operational visibility. |
| — | empty `address-family ipv6 unicast` with neighbor activation; no `network`, `redistribute` or policy | Required by FRR 10.7.1 peer keepalive initialization in the qualified research configuration. It carries no product unicast routing policy; underlay peers must not advertise IPv6 unicast routes. |

FRR 10.7.1 supports the per-VNI `vni`, `rd` and repeatable `route-target import/export` commands
under `address-family l2vpn evpn`; this was verified against the pinned source (`I`,
`bgpd/bgp_evpn_vty.c`) and the native reference integration. The generated configuration is checked
with `zebra -C` and a full `bgpd -C` where supported. The tested FRR 10.7.1 build asserts in
`bgpd -C` when parsing neighbor activation; the product then performs a reduced syntax check
(neighbor activate/RR-client lines removed) and uses the supervised daemon start as the final
activation gate. This is a runtime limitation, not a disabled validation step; see
[`evpn-implementation.md`](evpn-implementation.md) §6.

### 4.2 `zebra.conf` and `mgmtd.conf`

```text
frr version 10.7.1
frr defaults traditional
hostname evpn0
!
```

No debug command is enabled by default. Zebra learns the namespace's interfaces and VXLAN devices;
it does not create them. mgmtd loads the private YANG tree and brokers the daemons' configuration.
The generated configuration is read-only; the operator does not edit it.

### 4.3 What is deliberately absent

* No `log file` command. The qualified build rejected the `log file` configuration command; daemon
  stdout/stderr is captured by systemd. The exact logging flag is an IX-B gate.
* No `service integrated-vtysh-config`; the runtime does not write configuration back.
* No `password`/TCP-AO, `ebgp-multihop`, route-map, prefix-list or `next-hop-self` knob in v1. These
  are not hidden defaults; they are unsupported. The operator must use a directly reachable peer or
  the configured default gateway.
* No L3VNI, VRF, SVI, anycast-gateway, type 5, multihoming or SVD configuration.
* No MAC Mobility sequence-control command. FRR's native behavior is preserved; complete sequence
  processing and competing-advertisement resolution are unqualified.

## 5. Operational status commands

The EVPN package adds read-only op-mode commands. They run the private `vtysh` inside the owned
namespace and do not mutate configuration.

| EdgeOS command | Backing FRR/OS command | Purpose |
|---|---|---|
| `show evpn status` | `show evpn vni` plus `show bgp l2vpn evpn summary` | Instance, VNI, VTEP and session summary. |
| `show evpn vni` | `show evpn vni` | VNI inventory, local VTEP, bridge and remote VTEP count. |
| `show evpn vni <vni>` | `show evpn vni <vni>` | One VNI's state. |
| `show evpn mac` | `show evpn mac vni all` | Local and remote MAC state for all VNIs. |
| `show evpn mac vni <vni>` | `show evpn mac vni <vni>` | One VNI's MAC state. |
| `show evpn bgp summary` | `show bgp l2vpn evpn summary` | BGP EVPN neighbor state and prefix counts. |
| `show evpn routes` | `show bgp l2vpn evpn` | EVPN RIB view. |

The op-mode templates are installed under `/opt/vyatta/share/vyatta-op/templates/show/evpn/`.
They execute a wrapper that:

1. validates the instance name and the ownership record;
2. enters the owned namespace with the private runtime;
3. invokes `vtysh` with a fixed command;
4. returns the output without accepting arbitrary operator-supplied CLI fragments.

The wrapper does not expose a general `vtysh` shell through EdgeOS. An operator with root access can
still enter the namespace directly; the wrapper is the supported operational path.

## 6. Complete illustrative configurations

The examples use documentation IPv6 addressing (`2001:db8::/32`); IPv4 tenant traffic is carried
transparently but is not separately illustrated. They are configuration plans, not hardware-
qualified deployments. The tenant host addresses and physical port names are examples; replace them
with the site's values. The tenant bridge and its access port are set to MTU 1430 to match the VNI;
the reconciler rejects a tenant bridge whose effective MTU exceeds the VNI MTU.

### 6.1 Example 1 — existing static point-to-point VXLAN (unchanged)

This is the current supported static model. It does not use `protocols evpn`, does not start FRR and
does not create a namespace.

**Router A**

```text
configure

set interfaces ethernet eth1 address 2001:db8:10::1/64

set interfaces vxlan vxlan42 vni 42
set interfaces vxlan vxlan42 local-ip 2001:db8:10::1
set interfaces vxlan vxlan42 remote-ip 2001:db8:10::2
set interfaces vxlan vxlan42 port 4789
set interfaces vxlan vxlan42 mtu 1430
set interfaces vxlan vxlan42 address 2001:db8:42::1/64

commit
save
exit
```

**Router B**

```text
configure

set interfaces ethernet eth1 address 2001:db8:10::2/64

set interfaces vxlan vxlan42 vni 42
set interfaces vxlan vxlan42 local-ip 2001:db8:10::2
set interfaces vxlan vxlan42 remote-ip 2001:db8:10::1
set interfaces vxlan vxlan42 port 4789
set interfaces vxlan vxlan42 mtu 1430
set interfaces vxlan vxlan42 address 2001:db8:42::2/64

commit
save
exit
```

**Verify**

```bash
show interfaces
ip -j -d link show dev vxlan42
ping6 -c 3 2001:db8:42::2
```

The static model remains point-to-point. It does not learn remote VTEPs and does not use EVPN.

### 6.2 Example 2 — two-site IPv6 EVPN

Both sites are EdgeRouter X devices with an IPv6 underlay, one L2VNI and one tenant bridge. The
underlay parent `eth1` is dedicated to EVPN; the tenant bridge `br5001` uses `eth2` as its access
port. The VTEP addresses and the tenant addresses are distinct. The EdgeOS bridge owns tenant
Layer 3; the EVPN namespace extends its Layer 2 segment.

**Router A**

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
exit
```

**Router B**

```text
configure

set interfaces ethernet eth1 address 2001:db8:10::b/64
set interfaces ethernet eth2 description 'EVPN tenant access'
set interfaces ethernet eth2 mtu 1430

set interfaces bridge br5001 address 2001:db8:50::2/64
set interfaces bridge br5001 mtu 1430
set interfaces ethernet eth2 bridge-group bridge br5001

set protocols evpn evpn0 vtep underlay-interface eth1
set protocols evpn evpn0 vtep local-address 2001:db8:10::2/64

set protocols evpn evpn0 bgp local-as 65010
set protocols evpn evpn0 bgp router-id 10.0.0.2
set protocols evpn evpn0 bgp neighbor 2001:db8:10::1 remote-as 65010

set protocols evpn evpn0 vni 5001 mtu 1430
set protocols evpn evpn0 vni 5001 route-distinguisher 65010:2
set protocols evpn evpn0 vni 5001 route-target import 65010:5001
set protocols evpn evpn0 vni 5001 route-target export 65010:5001
set protocols evpn evpn0 vni 5001 tenant bridge br5001

commit
save
exit
```

**Tenant hosts**

| Site | Host address | Gateway |
|---|---|---|
| A | `2001:db8:50::10/64` | `2001:db8:50::1` |
| B | `2001:db8:50::20/64` | `2001:db8:50::2` |

**Verify**

```bash
show evpn status
show evpn vni 5001
show evpn mac vni 5001
show evpn bgp summary

# From a tenant host at A:
ping6 -c 5 2001:db8:50::20
```

**Notes**

* `eth1` carries both the EdgeOS underlay address and the EVPN macvlan. The macvlan's VTEP address
  `2001:db8:10::1` is not configured in the default namespace. The EdgeOS address (`::a` on A,
  `::b` on B) is separate and is not the VTEP.
* The EVPN reconciler creates `evpn0-u` in namespace `evpn0`, `vxlan5001`/`vb5001` in that
  namespace, and the veth pair `e0t5001`/`t5001`. None of those devices is configured in
  `config.boot`.
* `br5001` is an ordinary EdgeOS bridge. Its `eth2` port and tenant address are managed by EdgeOS.
  The EVPN veth is added as an unconfigured port by the reconciler; the IX-C gate must verify that
  EdgeOS bridge reconciliation preserves it.
* The example uses one VNI. Multiple VNI blocks are supported by the schema, but v1 qualification is
  expected to begin with one.

### 6.3 Example 3 — three-site IPv6 EVPN

Three sites share one tenant L2 segment (VNI 5001) but use a routed IPv6 underlay. Each site has a
different underlay /64 and a default gateway to the underlay core. The VTEP addresses are off-link
from each other, so each site configures `default-gateway`. iBGP is a full mesh: each site peers with
the other two. No route reflector is used in this example; the fourth example covers that.

**Underlay plan**

| Site | Underlay parent | EdgeOS underlay address | Core gateway | VTEP address | BGP router ID | RD |
|---|---|---|---|---|---|---|
| A | `eth1` | `2001:db8:1::a/64` | `2001:db8:1::1` | `2001:db8:1::10/64` | `10.0.0.1` | `65010:1` |
| B | `eth1` | `2001:db8:2::b/64` | `2001:db8:2::1` | `2001:db8:2::10/64` | `10.0.0.2` | `65010:2` |
| C | `eth1` | `2001:db8:3::c/64` | `2001:db8:3::1` | `2001:db8:3::10/64` | `10.0.0.3` | `65010:3` |

All three use AS 65010, VNI 5001, MTU 1430, RT `65010:5001`, and tenant prefix
`2001:db8:50::/64`. The core gateway `2001:db8:N::1` is an external underlay router, not the local
EdgeOS address; it routes the three /64s and is not shown.

**Router A**

```text
configure

set interfaces ethernet eth1 address 2001:db8:1::a/64
set interfaces ethernet eth2 description 'EVPN tenant access'
set interfaces ethernet eth2 mtu 1430

set interfaces bridge br5001 address 2001:db8:50::1/64
set interfaces bridge br5001 mtu 1430
set interfaces ethernet eth2 bridge-group bridge br5001

set protocols evpn evpn0 vtep underlay-interface eth1
set protocols evpn evpn0 vtep local-address 2001:db8:1::10/64
set protocols evpn evpn0 vtep default-gateway 2001:db8:1::1

set protocols evpn evpn0 bgp local-as 65010
set protocols evpn evpn0 bgp router-id 10.0.0.1
set protocols evpn evpn0 bgp neighbor 2001:db8:2::10 remote-as 65010
set protocols evpn evpn0 bgp neighbor 2001:db8:3::10 remote-as 65010

set protocols evpn evpn0 vni 5001 mtu 1430
set protocols evpn evpn0 vni 5001 route-distinguisher 65010:1
set protocols evpn evpn0 vni 5001 route-target import 65010:5001
set protocols evpn evpn0 vni 5001 route-target export 65010:5001
set protocols evpn evpn0 vni 5001 tenant bridge br5001

commit
save
exit
```

**Router B**

```text
configure

set interfaces ethernet eth1 address 2001:db8:2::b/64
set interfaces ethernet eth2 description 'EVPN tenant access'
set interfaces ethernet eth2 mtu 1430

set interfaces bridge br5001 address 2001:db8:50::2/64
set interfaces bridge br5001 mtu 1430
set interfaces ethernet eth2 bridge-group bridge br5001

set protocols evpn evpn0 vtep underlay-interface eth1
set protocols evpn evpn0 vtep local-address 2001:db8:2::10/64
set protocols evpn evpn0 vtep default-gateway 2001:db8:2::1

set protocols evpn evpn0 bgp local-as 65010
set protocols evpn evpn0 bgp router-id 10.0.0.2
set protocols evpn evpn0 bgp neighbor 2001:db8:1::10 remote-as 65010
set protocols evpn evpn0 bgp neighbor 2001:db8:3::10 remote-as 65010

set protocols evpn evpn0 vni 5001 mtu 1430
set protocols evpn evpn0 vni 5001 route-distinguisher 65010:2
set protocols evpn evpn0 vni 5001 route-target import 65010:5001
set protocols evpn evpn0 vni 5001 route-target export 65010:5001
set protocols evpn evpn0 vni 5001 tenant bridge br5001

commit
save
exit
```

**Router C**

```text
configure

set interfaces ethernet eth1 address 2001:db8:3::c/64
set interfaces ethernet eth2 description 'EVPN tenant access'
set interfaces ethernet eth2 mtu 1430

set interfaces bridge br5001 address 2001:db8:50::3/64
set interfaces bridge br5001 mtu 1430
set interfaces ethernet eth2 bridge-group bridge br5001

set protocols evpn evpn0 vtep underlay-interface eth1
set protocols evpn evpn0 vtep local-address 2001:db8:3::10/64
set protocols evpn evpn0 vtep default-gateway 2001:db8:3::1

set protocols evpn evpn0 bgp local-as 65010
set protocols evpn evpn0 bgp router-id 10.0.0.3
set protocols evpn evpn0 bgp neighbor 2001:db8:1::10 remote-as 65010
set protocols evpn evpn0 bgp neighbor 2001:db8:2::10 remote-as 65010

set protocols evpn evpn0 vni 5001 mtu 1430
set protocols evpn evpn0 vni 5001 route-distinguisher 65010:3
set protocols evpn evpn0 vni 5001 route-target import 65010:5001
set protocols evpn evpn0 vni 5001 route-target export 65010:5001
set protocols evpn evpn0 vni 5001 tenant bridge br5001

commit
save
exit
```

**Verify on each site**

```bash
show evpn status
show evpn bgp summary
show evpn vni 5001
show evpn mac vni 5001
```

From a tenant at A, verify known unicast to B and C, broadcast/unknown-unicast replication, and
withdrawal when one site's BGP session is stopped. The external underlay router must route the
VTEP /64s; the EVPN package does not install default-namespace routes.

**Notes**

* The `default-gateway` is on-link in each site's /64. The macvlan gets the connected route and the
  default route inside the namespace. The default namespace's own default route is unrelated.
* The tenant bridge addresses `2001:db8:50::1/64`, `::2/64`, `::3/64` are on the same EVPN-extended
  segment; the EdgeOS bridges own those addresses. The EVPN namespace is L2-only.
* Full-mesh iBGP is three sessions per site at three sites. The example is intended for a small
  fabric; the route-reflector example is the scaling alternative.

### 6.4 Example 4 — EVPN using an external route reflector

Two EdgeRouter X clients A and B use an external Linux FRR 10.7.1 route reflector. The RR has no
VXLAN device, no VNI and no tenant bridge; it only reflects EVPN routes. The clients are VTEPs.
All three are in AS 65010 and share the underlay prefix `2001:db8:10::/64`.

**Address plan**

| Node | Role | Address | Router ID | RD | VNI |
|---|---|---|---|---|---|
| RR | Route reflector only | `2001:db8:10::254/64` (`eth1`) | `10.0.0.254` | — | — |
| A | VTEP | `2001:db8:10::1/64` | `10.0.0.1` | `65010:1` | 5001 |
| B | VTEP | `2001:db8:10::2/64` | `10.0.0.2` | `65010:2` | 5001 |

**Router A (VTEP client)**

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
set protocols evpn evpn0 bgp neighbor 2001:db8:10::254 remote-as 65010

set protocols evpn evpn0 vni 5001 mtu 1430
set protocols evpn evpn0 vni 5001 route-distinguisher 65010:1
set protocols evpn evpn0 vni 5001 route-target import 65010:5001
set protocols evpn evpn0 vni 5001 route-target export 65010:5001
set protocols evpn evpn0 vni 5001 tenant bridge br5001

commit
save
exit
```

**Router B (VTEP client)**

```text
configure

set interfaces ethernet eth1 address 2001:db8:10::b/64
set interfaces ethernet eth2 description 'EVPN tenant access'
set interfaces ethernet eth2 mtu 1430

set interfaces bridge br5001 address 2001:db8:50::2/64
set interfaces bridge br5001 mtu 1430
set interfaces ethernet eth2 bridge-group bridge br5001

set protocols evpn evpn0 vtep underlay-interface eth1
set protocols evpn evpn0 vtep local-address 2001:db8:10::2/64

set protocols evpn evpn0 bgp local-as 65010
set protocols evpn evpn0 bgp router-id 10.0.0.2
set protocols evpn evpn0 bgp neighbor 2001:db8:10::254 remote-as 65010

set protocols evpn evpn0 vni 5001 mtu 1430
set protocols evpn evpn0 vni 5001 route-distinguisher 65010:2
set protocols evpn evpn0 vni 5001 route-target import 65010:5001
set protocols evpn evpn0 vni 5001 route-target export 65010:5001
set protocols evpn evpn0 vni 5001 tenant bridge br5001

commit
save
exit
```

**External route reflector (Linux FRR 10.7.1, illustrative)**

This is not an EdgeOS configuration and is not installed by `edgeos-evpn`. It is shown so the client
examples have a complete peer definition. The RR must not create a VXLAN device or advertise a VNI.

```text
router bgp 65010
 bgp router-id 10.0.0.254
 no bgp default ipv4-unicast
 neighbor 2001:db8:10::1 remote-as 65010
 neighbor 2001:db8:10::1 update-source eth1
 neighbor 2001:db8:10::2 remote-as 65010
 neighbor 2001:db8:10::2 update-source eth1
 !
 address-family l2vpn evpn
  neighbor 2001:db8:10::1 activate
  neighbor 2001:db8:10::1 route-reflector-client
  neighbor 2001:db8:10::2 activate
  neighbor 2001:db8:10::2 route-reflector-client
 exit-address-family
!
```

**Verify**

```bash
show evpn bgp summary
show evpn status
show evpn vni 5001
show evpn mac vni 5001
```

**Notes**

* The client does **not** set `route-reflector-client` for the RR; the RR sets that flag for its
  clients. Setting it on the client would be a different (incorrect) relationship.
* The RR is not a VTEP. It has no VNI, no tenant bridge and no `advertise-all-vni`; it reflects the
  clients' type 2/3 routes.
* The example uses an on-link RR address on the RR's `eth1`. If the RR is off-path, the
  VTEP next-hop reachability must be designed explicitly; `next-hop-self` and route-map policy are
  not v1 knobs.
* The clients use iBGP. eBGP is syntactically supported by the schema (`remote-as` differs), but v1
  generates `no bgp ebgp-requires-policy` and has no policy engine; this is a documented limitation.

## 7. Planned v1 functionality versus future features

| Feature | v1 status | Where it appears |
|---|---|---|
| IPv6 underlay, IPv6 VTEP, IPv6 BGP transport | Planned and in scope | Examples 2–4 |
| EVPN type 2 (MAC-only and MAC/IP) | Planned and in scope | Generated `advertise-all-vni`, zebra FDB |
| EVPN type 3 (IMET) and dynamic head-end replication | Planned and in scope | Multiple neighbors/VTEPs |
| Multiple remote VTEPs | Planned and in scope | Examples 3–4 |
| Route reflector relationships | Planned and in scope | Example 4 |
| Traditional one-VXLAN-device-per-VNI | Planned and in scope | Derived `vxlan<VNI>` |
| L2VNI / tenant L2 extension | Planned and in scope | `vni` + `tenant bridge` |
| Native EdgeOS configuration and status commands | Planned and in scope | §2, §5 |
| Explicit install/remove/upgrade/reboot lifecycle | Planned and in scope | Lifecycle document |
| IPv4 tenant traffic over the EVPN L2 segment | Supported by the dataplane, not separately qualified | Tenant bridge addresses |
| IPv4 EVPN underlay, VTEP or BGP transport | Not in v1 | Leaf types are IPv6-only |
| L3VNI, symmetric IRB, type 5 | Not implemented | No schema node |
| EVPN multihoming / Ethernet Segment | Not implemented | No schema node |
| Single VXLAN device (SVD) / collect-metadata | Not implemented | One device per VNI |
| MAC Mobility sequence processing | Native FRR behavior preserved; complete sequence processing and competing-advertisement resolution unqualified | No product knob; add competing-advertisement qualification to IX-C/IX-D |
| Hardware VXLAN offload / HNAT acceleration | Not implemented | Software forwarding; no hardware VXLAN/HNAT acceleration for the namespace path in the qualified research topology |
| Namespace-local firewall | Not in v1 | EdgeOS firewall coverage is path-dependent; no namespace firewall is provided |
| VLAN-to-VNI mapping | Not in v1 | One L2 segment per VNI |
| IPv6-only management (Level C) / CI (Level D) | Not achieved | Existing EdgeOS/installer limitations remain |

Do not add configuration for a future row. The schema will be extended when the feature and its
evidence exist; a rejected or ignored leaf would be an inactive knob.

## 8. Configuration migration and compatibility

* Existing `interfaces vxlan` configurations remain valid and unchanged. The EVPN tree is absent on
  a static-only installation.
* A static point-to-point VXLAN is not automatically converted to EVPN. Migration is a deliberate
  configuration replacement: create the tenant bridge, add `protocols evpn`, commit, verify, then
  remove the static VXLAN if the same segment is being moved. Do not run both on the same segment.
* Within the 0.4.x line, new optional leaves may be added; existing v1 keys keep their meaning. A
  removed or renamed key requires a major/minor release decision and a migration note.
* A failed commit is not saved. The existing EdgeOS rule applies: compare the active configuration
  with the kernel/FRR state and re-converge before saving.
* The schema is an EdgeOS configuration tree, not a FRR configuration file. Operators do not edit
  `/run/edgeos-evpn/<instance>/frr/*.conf`; those files are regenerated and are not persistent.

## 9. Open items for IX-C

1. Validate the exact `protocols evpn` template grammar and commit ordering on the emulated EdgeOS
   3.0.1 engine, especially the interaction between `interfaces bridge` and the EVPN end handler.
2. Confirm that EdgeOS bridge reconciliation preserves the unconfigured veth host port across
   add/remove of another member and a bridge address change; this blocks IX-C if it fails.
3. Confirm the `neighbor ... update-source <address>` form and the per-VNI `rd`/`route-target`
   configuration with the actual runtime, not only the pinned source.
4. Confirm the op-mode wrapper's permissions and output formatting under the EdgeOS CLI.
5. Confirm that a disabled instance starts no daemon, creates no namespace and removes only owned
   objects.
6. Confirm that a failed VNI creation leaves the previous generation intact or fully quiesced, with
   no stale remote FDB entries and no default-namespace mutation.
7. Confirm whether the runtime exposes a bare `show evpn` summary; if not, keep `show evpn status`
   as a composite of `show evpn vni` and the BGP summary.
8. Record native FRR competing-advertisement behavior; do not add a MAC Mobility sequence-control
   leaf or claim complete sequence processing without evidence.
