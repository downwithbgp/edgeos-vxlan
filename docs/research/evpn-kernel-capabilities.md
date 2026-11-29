# EVPN Phase I: EdgeOS kernel capabilities and multipoint VXLAN feasibility

**Status:** research record, 2026-11-29.
**Base commit:** `9414cd1e71f4923a6b784e888134aa1f9eedd0ba` (`main`).
**Branch:** `research/evpn-kernel-capabilities`.
**Scope:** Phase I source assessment plus a limited Phase II dataplane proof of concept. This is not a qualification record and does not authorize production changes.
**Target:** EdgeRouter X (`ER-e50`), EdgeOS 3.0.1, Linux `4.14.54-UBNT`, MIPS32_R2 little-endian userspace.

## 1. Executive answer

The exact EdgeOS kernel provides the fundamental **L2 VXLAN dataplane primitives** required for a traditional, one-device-per-VNI EVPN/VXLAN design:

* a VXLAN device with a fixed VNI, an IPv6 local VTEP address, **no fixed remote and no multicast group**;
* IPv6 remote VTEP addresses in `AF_BRIDGE` FDB entries (`NDA_DST` of 16 bytes);
* unicast remote-MAC entries that replace and withdraw;
* an all-zero Ethernet replication entry with **multiple IPv6 destinations** for head-end replication;
* per-destination removal from that replication list;
* `NTF_EXT_LEARNED` entries that are exempt from VXLAN ageing;
* the `NTF_MASTER|NTF_SELF` dispatch that lets one netlink request populate both the bridge master FDB and the VXLAN encapsulation FDB;
* FDB notifications consumed by a control plane;
* independent VXLAN learning and bridge-port learning controls.

The contemporary three-VTEP experiment delivered actual TCP/UDP traffic, IPv6 Neighbor Discovery, IPv6 multicast, broadcast and unknown-unicast replication, FDB insertion/replacement/withdrawal, VNI isolation, interface recreation and a dataplane MAC-move simulation. The final run recorded **36 PASS, 0 FAIL, 3 INFO**. All observations are off-device contemporary Linux (`N`/`N6`); none is physical ER-X evidence.

The remaining gaps are not in the basic L2 dataplane. They are:

1. **FRR integration and resource fit** on a 256 MB MIPS32 ER-X, including a libyang >= 2.1.128 dependency and the lack of a current MIPS build.
2. **Routing-daemon coexistence**: EdgeOS already owns kernel routes and FDB state through its Quagga-family stack. A second Zebra/BGP process in the same network namespace has no ownership boundary.
3. **Kernel features deferred to later phases**: the VRF implementation is present in the kernel source but `CONFIG_NET_VRF` is disabled in the shipped configuration; there is no implemented bridge-port neighbor-suppression handler; `NTF_STICKY` is absent, so a sticky entry can install but its move protection is not enforced; single-VXLAN-device (SVD) operation is not qualified.
4. **Physical qualification**: no ER-X access was used for this EVPN research. The earlier v0.3.0 hardware session did not exercise EVPN FDB or multipoint forwarding. Hardware, MIPS module loading and performance remain Phase V.

**Recommendation:** proceed with Phase II and a limited Phase III using the traditional dataplane: one VXLAN device per L2VNI, one bridge per L2VNI, IPv6 local VTEP, no fixed remote, head-end replication, and an EVPN type 2/3 control plane. **No control-plane placement is selected by this research.** Native FRR, isolated FRR, and external control with a local agent remain alternatives until the embedded build/RSS requirements and the coexistence/synchronization design are measured. The kernel capability result does not choose among them.

## 2. Baseline and exact lineage

### 2.1 Repository baseline

* `bash test/run.sh`: **376 checks, all passing** before and after this research branch. The new research harness is syntax-checked by the repository runner but is not a qualification suite.
* `crane.txt` is preserved untracked. No product userspace, template, installer, package, kernel-module, CI or release file was changed.
* No ER-X access for this EVPN research, production configuration change, routing change or package installation occurred. The earlier v0.3.0 hardware session did not exercise EVPN FDB or multipoint forwarding.

### 2.2 Vendor kernel

The vendor GPL archive is `GPL.mtk.v3.0.0-rc.9.5753457.tar.bz2`, SHA-256 `4f2ba6fd6b8655582e9090bbc1da96c656cd46841992376811a014970b149fb9` (established by ENG-IPV6-09). The extracted kernel is Linux 4.14.54 with localversion `-UBNT`.

The relevant file identities are recorded in [`evidence/evpn-target-facts.txt`](evidence/evpn-target-facts.txt):

| File | SHA-256 |
|---|---|
| `drivers/net/vxlan.c` | `161c0e8411d529473360d4f91e7c315d4466de3837c68fe58845b07cf75e8b02` |
| `include/net/vxlan.h` | `158773e5a26185d983e1b7b0e83abd4286d1e54f95d4af3f8b2dca4363220dcf` |
| `net/core/rtnetlink.c` | `c2a7e77910a64cb6d5821864231340f1b86884c9fb82ab23f9a6829afce55382` |
| `net/bridge/br_fdb.c` | `076643ff28bd6082be8d75416c75d53ef604b16cc0b544e5ab830e59f6e97f82` |
| `include/uapi/linux/neighbour.h` | `b514c67b4394b4787dfb81be6c457d233c36fa7650fd253440a28bef0f21f1dd` |

`drivers/net/vxlan.c` is byte-identical to upstream stable v4.14.54; the PMTUD record established the same identity for the related IPv6 tunnel files. The project-built `vxlan.ko` is `7c346342…`; the firmware does not ship it (`docs/kernel-provenance.md`). It reports `vermagic: 4.14.54-UBNT SMP mod_unload MIPS32_R2 32BIT`, `depends: udp_tunnel,ip6_udp_tunnel`. The packaged patched `udp_tunnel.ko` is `6d58ee59…`; `ip6_udp_tunnel` is the stock EdgeOS module loaded by the package post-install script (`modprobe ip6_udp_tunnel`).

Kernel configuration relevant to this assessment:

```
CONFIG_VXLAN=m
CONFIG_NET_UDP_TUNNEL=m
CONFIG_IPV6=m
CONFIG_BRIDGE=m
CONFIG_NET_NS=y
# CONFIG_MODVERSIONS is not set
```

The VRF implementation is present in the kernel source (`drivers/net/Kconfig:471` defines `NET_VRF`), but `CONFIG_NET_VRF` is not set in the shipped configuration. This is a configuration/build gap, not an absence of VRF code from the 4.14 source; no target VRF runtime was exercised. `CONFIG_IPV6_MROUTE=y` is present, so underlay IPv6 multicast is possible, but this research prefers ingress/head-end replication and does not rely on it.

### 2.3 Target userspace

The actual 3.0.1 `ip` binary was inspected in `docs/issue-3-ipv6-assessment.md` (firmware `ER-e50.v3.0.1.5862409.250924.1407`): UBNT `ubnt-platform` package `1:0.1.18+t5862411…`, with JSON output and the VXLAN keys `local6`, `remote6`, `group6`. That establishes a JSON-capable iproute2 lineage at or after upstream v4.14.

The 3.0.0-rc9 vendor GPL source archive additionally contains `iproute2-4.18` source. Its `bridge/fdb.c` supports:

* `dst IPADDR` with `get_addr()` accepting IPv6;
* `append` → `NLM_F_CREATE|NLM_F_APPEND`;
* `replace` → `NLM_F_CREATE|NLM_F_REPLACE`;
* the `extern_learn` input token (line 415).

Its `ip/iplink_vxlan.c` supports `nolearning` and `IFLA_VXLAN_LOCAL6`. The exact 3.0.1 `bridge` binary was **not** inspected; the 3.0.0-rc9 ER-e50 build selects a different, older iproute2 subtree. The target-userspace classification is therefore **strongly indicated**, not executed. This does not block a control plane: FRR and a local agent use rtnetlink directly, not the `bridge` CLI.

### 2.4 Evidence boundary and non-claims

This record deliberately separates four evidence classes:

| Area | What was actually established | Class |
|---|---|---|
| Exact target kernel | Source inspection of Linux `4.14.54-UBNT`; `drivers/net/vxlan.c` is byte-identical to upstream v4.14.54 | **I** |
| Contemporary reference | Three-VTEP dataplane run on Linux 6.8.0-149 in an isolated IPv6-only namespace topology | **N6** |
| Target userspace | 3.0.1 `ip` binary strings and vendor `iproute2-4.18` source; the exact 3.0.1 `bridge` CLI was not executed | **I**, CLI unqualified |
| Physical ER-X | Not exercised for EVPN; no module load, MIPS timing or hardware FDB/ND test | **—** |

Consequences:

* The 6.8 results are not target-runtime evidence. They show that the primitives can build a working multipoint fabric on a contemporary kernel; they do not prove the 4.14 dataplane on the ER-X.
* Successful FDB installation is **not** proof of correct forwarding, ageing, withdrawal propagation, restart reconciliation or MAC mobility. The harness records FDB-state assertions separately from application/capture forwarding and lifecycle assertions.
* The exact target `bridge` CLI is explicitly unqualified. The vendor source is evidence that the interface exists in that lineage, not that the 3.0.1 binary was executed.
* The three `INFO` results are not full packet-capture assertions; section 5.3 states what each one does and does not demonstrate.
* Physical ER-X behavior remains unqualified. The earlier v0.3.0 hardware session did not exercise EVPN/VXLAN multipoint state.

## 3. Standards analysis

### 3.1 Keep three address families separate

| Layer | Question | Evidence in this design |
|---|---|---|
| BGP TCP transport | Which family reaches the peer? | IPv6 BGP session is independent of the EVPN payload. |
| VTEP outer encapsulation | Which family carries VXLAN UDP? | IPv6 VTEP local/remote addresses and an IPv6 underlay. |
| Tenant/overlay | What does the inner Ethernet frame carry? | IPv4, IPv6 or both; independent of the outer family. |

An IPv6 BGP session alone does **not** demonstrate IPv6 VTEP support. A 32-bit BGP Identifier or an RD written in dotted-decimal notation does **not** by itself require IPv4 connectivity: RFC 6286 §2.1 relaxes the BGP Identifier to a 4-octet non-zero integer unique within the AS; RFC 4364 §4.2 defines RD Type 0 (2-byte ASN + 4-byte number) and Type 2 (4-byte ASN + 2-byte number), neither of which is an IPv4 address.

### 3.2 VXLAN and EVPN requirements used here

* **RFC 7348 §4–§5**: VXLAN is an Ethernet-over-UDP tunnel with an 8-byte header, a 24-bit VNI, and a destination UDP port (IANA 4789). It describes both a flood-and-learn control plane and the possibility of another control plane; this project uses the latter. It does not itself specify EVPN.
* **RFC 7432 §7.2**: type 2 MAC/IP Advertisement carries RD, ESI, Ethernet Tag, MAC length/address, optional IP length/address (0, 4 or 16 octets), and MPLS Label1/Label2. For VXLAN, RFC 8365 reuses the label field for the VNI.
* **RFC 7432 §7.3**: type 3 Inclusive Multicast Ethernet Tag carries RD, Ethernet Tag, IP Address Length and a 4- or 16-octet Originating Router's IP Address. This is the head-end-replication membership signal.
* **RFC 7432 §9.2**: remote MAC reachability is learned in the control plane from type 2 routes, not only from data-plane source learning.
* **RFC 7432 §11.1–§11.2**: the type 3 route carries the PMSI Tunnel attribute; for ingress replication the tunnel type is Ingress Replication and the tunnel identifier is a routable PE address. The route's next hop is an IPv4 **or IPv6** address of the advertising PE.
* **RFC 7432 §12**: unknown-unicast flooding and split-horizon rules; a PE that received a frame from another PE must not send it back to other PEs. This is a control-plane forwarding rule, not a Linux bridge automatic behavior.
* **RFC 7432 §15**: MAC mobility uses withdrawals and the MAC Mobility extended community with sequence numbers. The experiment here simulates only the resulting FDB change; it does not implement the BGP procedure.
* **RFC 8365 §5.1.1–§5.1.2**: VNI scope and VNI-to-EVI mapping. The initial design uses one VNI per EVI/L2VNI.
* **RFC 8365 §5.1.3**: for VXLAN/NVGRE, the VNI is carried in the MPLS Label1 field of type 2, the label field of Ethernet A-D per EVI, and the PMSI label field of type 3. The Ethernet Tag is zero for VLAN-based service. The BGP Encapsulation Extended Community (RFC 5512) identifies the encapsulation type (VXLAN value 8). The MP_REACH next hop MUST be the IPv4 **or IPv6** address of the NVE. The remaining fields follow RFC 7432.
* **RFC 4760 §3**: MP_REACH_NLRI carries AFI, SAFI, a one-octet next-hop length, and a variable next-hop field. The next-hop family is identified by the AFI/SAFI definition and its length; for EVPN the AFI/SAFI is 25/70. FRR uses the next-hop length to select IPv4 vs IPv6.
* **RFC 8950**: specifies IPv4/IPv6-VPN NLRI with an IPv6 next hop, and documents the general AFI/SAFI next-hop-family separation. It is a useful precedent, but it is not an EVPN-specific IPv6-VTEP specification; RFC 8365 §5.1.3 is the direct EVPN statement used here.
* **RFC 9161**: EVPN Proxy ARP/ND operational functions, including the ARP/ND Extended Community. Relevant to optional neighbor suppression, not required for basic L2 forwarding.
* **RFC 9135 / RFC 9136**: integrated routing and bridging, and IP Prefix (type 5) advertisement. Roadmap context only; both are deferred.

### 3.3 Errata and current specifications

* RFC 7432 has verified technical errata 5554: the 20-bit MPLS label value is encoded in the **high-order 20 bits** of the 3-octet label field for §7.1, §7.2 and §7.5. This matters to the VNI-as-label encoding. RFC 7432 is updated by RFC 8584, RFC 9161, RFC 9572, RFC 9573 and RFC 9746.
* RFC 7348 has verified editorial errata 4990 (a figure spelling error); it does not change the VXLAN header or VNI semantics.
* RFC 8365 has two errata held for document update (5497, 6336). Neither changes the VNI-in-label or next-hop statements used above.
* No EVPN-specific RFC was found that redefines the VTEP next-hop family. The controlling statements are RFC 7432 §11.1 and RFC 8365 §5.1.3: the next hop may be IPv4 or IPv6.

### 3.4 What a control plane must program in this architecture

For a traditional one-VNI VXLAN device with no fixed remote, the minimum kernel state is:

1. `bridge fdb replace <remote-mac> dev vxlanN master self dst <remote-vtep-ipv6> static extern_learn` — one request that creates the bridge master entry (destination is the VXLAN port) and the VXLAN self entry (destination is the remote VTEP).
2. `bridge fdb append 00:00:00:00:00:00 dev vxlanN self dst <remote-vtep-ipv6> static extern_learn` — one entry in the head-end replication list for each remote VTEP that advertised a type 3 route.
3. Withdraw the matching entries on route withdrawal; replace the self destination on a MAC move.
4. Keep local access-port MACs in the bridge master FDB; keep VXLAN and bridge learning off on the tunnel port when the control plane owns remote state.

The Linux bridge master FDB answers "which port?"; the VXLAN self FDB answers "which remote VTEP?" They are separate tables and both are required for known unicast. This distinction is the central dataplane contract in the target kernel.

## 4. Exact target kernel capability analysis

### 4.1 Method and classifications

Each capability was traced from the netlink/UAPI entry point through the target implementation and applicable runtime condition. A constant in a header was not treated as implementation. Classifications:

* **Present** — implemented in the exact target source.
* **Present, conditional** — implemented but depends on configuration or a subsystem.
* **Later** — only in a later kernel revision.
* **CLI-unverified** — kernel supports it but the exact target iproute2 path was not executed.
* **Unsupported** — no implementation in the target.
* **Unresolved** — insufficient evidence.

Evidence classes follow the repository rule: **I** implementation/source, **A** automated off-device, **N** general Linux namespace, **N6** isolated IPv6-only namespace, **N6-R** reconciler with doubles, **H** hardware, **L** inferred, **—** not exercised.

### 4.2 No-remote IPv6 VXLAN device

The target accepts a VXLAN device with `local6` and no remote/group:

* `vxlan_config_validate()` (`drivers/net/vxlan.c:2920`) starts with empty `remote_ip` and `saddr`; lines 2943–2950 copy the local family onto the remote family. With `IFLA_VXLAN_LOCAL6` (`vxlan_nl2conf()` line 3238–3247), `saddr` is `AF_INET6`, so `remote_ip` becomes `AF_INET6` with an all-zero address.
* The `AF_INET6` local address sets `VXLAN_F_IPV6` (`vxlan_config_validate()` line 2969–2971), so `vxlan_sock_add()` creates an IPv6 UDP socket (`vxlan_sock_add()` around line 2898–2912; `vxlan_create_sock()` with `udp_sock_create6`).
* `__vxlan_dev_create()` creates the implicit all-zero FDB entry only when the default remote is non-any (`drivers/net/vxlan.c:3171`). A no-remote device therefore starts with no implicit remote entry.
* `vxlan_fdb_add()` compares the FDB address family with `vxlan->default_dst.remote_ip.sa.sa_family` (`drivers/net/vxlan.c:864`). Because the no-remote IPv6 device's default family is `AF_INET6`, an IPv6 `NDA_DST` is accepted. This is the exact source path that makes a no-remote IPv6 VTEP work with IPv6 remote FDB entries.

This is a source-level conclusion (`I`). The contemporary 6.8 run (`N6`) confirms the same construction and forwarding behavior.

### 4.3 FDB parse, add, replace, append and delete

| Operation | Target implementation | Condition/limitation |
|---|---|---|
| Parse `NDA_DST` IPv4/IPv6 | `vxlan_fdb_parse()` lines 774–835; `vxlan_nla_get_addr()` | 16-byte IPv6 accepted; family check at line 864 |
| Add/replace/append | `vxlan_fdb_add()` line 839 → `vxlan_fdb_create()` line 642 | state must include `NUD_PERMANENT` or `NUD_REACHABLE`; `NDA_DST` required |
| Replace a unicast destination | `vxlan_fdb_replace()` lines 492–511, called for `NLM_F_REPLACE` at 670–677 | updates the first remote destination; not used for multicast/zero MAC |
| Append a replication destination | `vxlan_fdb_append()` lines 515–543, called for `NLM_F_APPEND` at 679–687 | only multicast or all-zero MAC; duplicate destination is ignored by `vxlan_fdb_find_rdst()` |
| Delete one destination | `__vxlan_fdb_delete()` lines 875–905 | if the matching remote is not the only one, removes that destination; if it is the only one, destroys the whole FDB entry |
| Delete an entry | `vxlan_fdb_delete()` line 909 | `NDA_DST` absent means delete the whole entry |

The per-destination deletion behavior is important for type 3 withdrawal: deleting the last remote destination deletes the all-zero entry; appending a new destination later recreates it. The control plane must treat the all-zero entry as a set, not as an immutable object.

`vxlan_xmit()` (`drivers/net/vxlan.c:2245–2328`) looks up the inner destination MAC, falls back to the all-zero entry when absent, and iterates every remote destination, cloning the skb for all but the last. This is the head-end replication implementation. It does not itself provide EVPN split-horizon: a frame received from one VTEP and flooded by the bridge can be sent to another VTEP if the bridge has another VXLAN port and the flood list includes it.

`vxlan_cleanup()` (`drivers/net/vxlan.c:2335–2360`) skips `NUD_PERMANENT`, `NUD_NOARP` and `NTF_EXT_LEARNED` entries. That is the source basis for a control-plane FDB entry that should not age out.

### 4.4 Netlink dispatch and learning

`rtnl_fdb_add()` (`net/core/rtnetlink.c:3043`) is the critical dispatch:

* if `ndm_flags` is zero or contains `NTF_MASTER`, and the device is a bridge port, it calls the bridge master's `ndo_fdb_add` and clears `NTF_MASTER`;
* if `NTF_SELF` remains, it calls the device's `ndo_fdb_add` and clears `NTF_SELF`;
* it returns the error from the last operation. A combined `master self` request can therefore leave the bridge half installed if the VXLAN half fails. The control plane must be able to reconcile partial state.

`br_fdb_add()` (`net/bridge/br_fdb.c:869`) accepts `NUD_PERMANENT`, `NUD_NOARP` or `NUD_REACHABLE`; with `NTF_EXT_LEARNED` it calls `br_fdb_external_learn_add()` (`br_fdb.c:1069`), creating a bridge entry marked `added_by_external_learn`. `br_fdb_cleanup()` (`br_fdb.c:315`) skips such entries. This is why the combined FRR-style request works on the target.

`vxlan_fdb_add()` accepts a state containing `NUD_PERMANENT` or `NUD_REACHABLE`. FRR's sticky remote-MAC request sets `NUD_REACHABLE|NUD_NOARP`, so the entry installs; however, `NTF_STICKY` is absent from the target UAPI and its move-protection semantics are not implemented (section 6.3).

`NTF_EXT_LEARNED` is present in the target UAPI (`include/uapi/linux/neighbour.h:44`) and is stored in the VXLAN FDB flags. `NTF_STICKY` is absent from the target UAPI. `NTF_OFFLOADED` is present but hardware offload is not in scope.

Learning is independent:

* VXLAN learning is `VXLAN_F_LEARN`; `nolearning` clears it in `vxlan_nl2conf()` (target line 3265–3270), and receive-side snooping is gated by it in `vxlan_set_mac()` (line 1299).
* Bridge port learning is `BR_LEARNING`; `bridge link set dev vxlanN learning off` clears the bridge port flag (`net/bridge/br_if.c:364`, `br_input.c:152/237`).

The experiment confirmed both: with VXLAN `nolearning` and bridge-port `learning off`, the bridge learned a source MAC on the VXLAN port only when bridge learning was explicitly re-enabled, while the VXLAN self table remained empty.

### 4.5 Notifications and interface lifecycle

`vxlan_fdb_notify()` (`drivers/net/vxlan.c:356`) sends `RTM_NEWNEIGH`/`RTM_DELNEIGH` on `RTNLGRP_NEIGH`; `vxlan_fdb_info()` (`:272`) uses `AF_BRIDGE`, `NDA_LLADDR`, `NDA_DST`, `NDA_VNI`/`NDA_SRC_VNI` as applicable. `br_fdb_notify()` (`net/bridge/br_fdb.c:680`) sends the corresponding bridge-side notifications. `bridge monitor fdb` observed add/replace/delete notifications in the experiment; the target source has the same path.

Deleting the VXLAN device removes its self FDB entries and its bridge port; recreating it with the same VNI/local/port and reprogramming the remote entries restored forwarding. The target has no persistent FDB state across device deletion; a control plane must resynchronize.

### 4.6 Features not present or not usable

* **VRF**: the 4.14 source contains the VRF implementation (`drivers/net/Kconfig:471` defines `NET_VRF`), but `CONFIG_NET_VRF` is not set in the shipped configuration. This is a shipped-build configuration gap, not a source-level absence; no target VRF runtime was exercised. L3VNI/VRF work would require a kernel rebuild and is a future-phase blocker, not an L2 blocker.
* **Bridge-port neighbor suppression**: `IFLA_BRPORT_NEIGH_SUPPRESS` appears in `include/uapi/linux/if_link.h:329`, but `net/bridge/br_netlink.c` has no policy entry or `br_set_port_flag()` call for it. The constant is not an implementation. `bridge link set ... neigh_suppress on` would be ignored (or rejected by the target iproute2). This does not mean the kernel lacks IPv6 neighbor entries: the neighbor subsystem and `NUD_NOARP`/`NTF_EXT_LEARNED` are present. The absent feature is the VXLAN/bridge-port suppression behavior. FRR's optional ARP/ND suppression instead uses remote neighbor entries on an SVI; that SVI-based mechanism is a separate, unqualified architecture.
* **Sticky MAC**: target lacks `NTF_STICKY`. FRR's sticky remote-MAC request uses `NUD_REACHABLE|NUD_NOARP` and `NTF_STICKY`; the state passes the target's bitmask check, but the unknown sticky flag is ignored and the kernel does not enforce sticky move protection. Normal remote MACs use `NUD_REACHABLE` and work.
* **Single VXLAN device (SVD)**: `IFLA_VXLAN_COLLECT_METADATA` exists and the metadata/`src_vni` FDB path is present, but the initial architecture deliberately uses one device per VNI. SVD is not qualified and is deferred.
* **`bridge fdb get`/`ndo_fdb_get`**: introduced after 4.14 (`474c3c896ff2`, 2018-12-16) and absent from the target. FRR's normal MAC/FDB paths use dumps and notifications, not this operation; not a blocker for the selected design.
* **Overlay hardware offload**: not exercised and not required.

### 4.7 Relevant upstream history

The vendor tree has no usable full upstream history (single import commit). The following upstream commits were identified from the Linux commit API and match the target source state or the later gaps:

| Commit | Version/date | Relevance |
|---|---|---|
| `e4c7ed415387` | 2013-08-31 | vxlan: add IPv6 support |
| `58e4c767046a` | 2013-06-25 | fdb: allow multiple destinations for the all-zero MAC (head-end replication primitive) |
| `bc7892ba3999` | 2013-06-25 | allow removal of a single destination from an FDB entry |
| `906dc186e020` | 2013-07-19 | fdb replace an existing entry |
| `e277de5f3f7d` | 2015-10-16 | tunnels: don't require a remote endpoint during creation (no-remote device) |
| `b1be00a6c39f` | 2015-09-24 | support IPv4 and IPv6 sockets in one VXLAN device |
| `7bda701e0123` | 2014-01-03 | mark `VXLAN_F_IPV6` properly |
| `def499c929a7` | 2017-03-27 | don't age `NTF_EXT_LEARNED` FDB entries |
| `efb5f68f3299` | 2017-01-24 | don't age static remote MAC entries |
| `3ad7a4b141eb` | 2017-02-01 | FDB/learning in `COLLECT_METADATA` mode (SVD precursor; not used) |
| `49f810f00fa3` | 2017-06-19 | multiple VXLANs with same VNI for IPv6 link-local addresses |
| `474c3c896ff2` | 2018-12-16 | `ndo_fdb_get` (later; absent) |
| `0ec566aacc26` | 2018-11-21 | don't override user-added entries with external-learned ones (later; target lacks this protection) |
| `aab8cc3630e3` | 2018-12-03 | VXLAN underlay in a non-default VRF (later; target lacks VRF) |

The later commits matter for coexistence: a user-added static FDB entry and an external-learned entry can interact differently on 4.14 than on current kernels. A control plane must not share FDB ownership with an operator unless that behavior is qualified.

## 5. Contemporary three-VTEP experiment

### 5.1 Topology and method

The reusable harness is `test/research/vxlan-multipoint.sh`. It creates seven private namespaces:

```
 ep-a --- vtep-a ---\
 ep-b --- vtep-b ---- transit (IPv6-only routed)
 ep-c --- vtep-c ---/
```

* Underlay: `2001:db8:ff:1::/64`, `:2::/64`, `:3::/64`; VTEP addresses `::a`, `::b`, `::c`; transit router `::1` on each link. IPv6 forwarding only.
* Overlay: `2001:db8:100::/64` on `br100` at each VTEP; endpoints `::a`, `::b`, `::c`, MACs `02:00:00:00:00:0a/0b/0c`.
* VXLAN: VNI 100, local IPv6 VTEP, UDP 4789, `nolearning`, no fixed remote, bridge master.
* Bridge port `vxlan100` has `learning off`.
* FDB: local MAC on the access port; remote MAC as `master self dst <vtep> static extern_learn`; all-zero entry as `self dst <vtep> static extern_learn`.
* MTU: underlay 1500, overlay/bridge/endpoint 1400. The 1300-byte inner payload test produced an outer 1418-byte packet with no fragmentation.
* The harness uses documentation address space and only private namespaces. It requires root/CAP_NET_ADMIN, iproute2, tcpdump, ping and Python 3.

A representative run:

```bash
sudo -E env EVPN_EVIDENCE_DIR=/tmp/evpn-evidence \
  EVPN_SUFFIX=f1 bash test/research/vxlan-multipoint.sh
```

### 5.2 Results

Final run: **36 PASS, 0 FAIL, 3 INFO**. Full results are in [`evidence/evpn-multipoint-results.tsv`](evidence/evpn-multipoint-results.tsv) and [`evidence/evpn-multipoint-summary.txt`](evidence/evpn-multipoint-summary.txt).

The count is not one undifferentiated "works" result. The harness separates these evidence types:

| Evidence type | Tests | What it establishes |
|---|---|---|
| FDB installation/state | T10, T11, T12, T13, T16 | The kernel accepted, replaced or removed the intended bridge/self entries. This is not, by itself, proof of forwarding. |
| Forwarding | T02, T03, T04, T07, T08, T09, T10, T11, T13, T17, T18-before, T18-after | Application delivery and/or packet capture confirms the dataplane path for the tested case. |
| Lifecycle | T16, T17, T18 | Interface deletion/recreation, VNI isolation and MAC relocation were exercised. |
| `INFO` | T12, T18-path, T21 | Partial evidence; see section 5.3. These are excluded from the `PASS` count. |

| Area | Observation |
|---|---|
| Baseline | IPv6 underlay A→B/A→C and overlay A→B/A→C reachable |
| Known unicast A→B | 5/5 UDP datagrams and 4096-byte TCP delivered; C saw 0 inner-UDP packets for the flow |
| Known unicast A→C | 5/5 UDP delivered; B saw 0 inner-UDP packets for the flow |
| Bidirectional | TCP A→B and B→A |
| Neighbor Discovery | NS=1, NA=1; A resolved B's MAC; a permanent neighbor entry also worked |
| IPv6 multicast | `ff02::1` delivered to both B and C |
| Broadcast | one outer copy to each of B/C; one inner copy at each endpoint |
| Unknown unicast | one outer copy to each of B/C when A's self entry was removed |
| Dynamic insertion | C saw the flood copy before insertion, zero after insertion |
| Replacement | A's FDB moved to C; B saw none, C saw the frame; reverting restored B |
| Withdrawal | removing the self entry and B's flood destination lost B's copy; C's remaining flood copy still arrived |
| Per-destination flood delete | FDB retained B's destination and removed C's; A sent one copy (B's receive capture was missed in this run) |
| Duplicate flood append | one FDB entry and one copy at C; the duplicate destination was deduplicated |
| Missing flood list | no BUM delivery to B or C |
| Learning | `nolearning` + bridge `learning off`; bridge learning on/off is independent of the VXLAN self table |
| Notifications | `RTM_NEWNEIGH`/`RTM_DELNEIGH` observed for add/replace/delete |
| Interface recreation | delete + recreate + reprogram restored forwarding |
| VNI isolation | A emitted VNI 100 toward B; B had only VXLAN 101; no inner delivery |
| Split horizon | with a second VXLAN port on B, B re-encapsulated a frame from A into VNI 200 toward C: no automatic EVPN split-horizon |
| IPv4 absence | no IPv4 address/route in the underlay namespaces; no IPv4 packet in the captured text; IPv4 ping failed |
| MTU | 1300-byte ping and 8192-byte TCP at overlay MTU; outer 1418 bytes; no fragment |
| MAC mobility | stale A entry kept sending to B (no delivery at the moved endpoint); replacing to C restored TCP; FDB at A showed C; B had no local B |

Representative evidence:

* [`evpn-t02-underlay-a.txt`](evidence/evpn-t02-underlay-a.txt), [`evpn-t02-underlay-c.txt`](evidence/evpn-t02-underlay-c.txt), [`evpn-t02-udp-a-b.txt`](evidence/evpn-t02-udp-a-b.txt)
* [`evpn-t07-underlay-a.txt`](evidence/evpn-t07-underlay-a.txt), [`evpn-t07-broadcast-b.txt`](evidence/evpn-t07-broadcast-b.txt), [`evpn-t07-broadcast-c.txt`](evidence/evpn-t07-broadcast-c.txt)
* [`evpn-t10-fdb.txt`](evidence/evpn-t10-fdb.txt), [`evpn-t10-replaced-c.txt`](evidence/evpn-t10-replaced-c.txt)
* [`evpn-t13-fdb.txt`](evidence/evpn-t13-fdb.txt), [`evpn-t13-duplicate-c.txt`](evidence/evpn-t13-duplicate-c.txt)
* [`evpn-t18-fdb-before.txt`](evidence/evpn-t18-fdb-before.txt), [`evpn-t18-fdb-after.txt`](evidence/evpn-t18-fdb-after.txt), [`evpn-t18-after-c.txt`](evidence/evpn-t18-after-c.txt)
* [`evpn-t21-split-horizon-c.txt`](evidence/evpn-t21-split-horizon-c.txt)
* [`evpn-ipv4-state.txt`](evidence/evpn-ipv4-state.txt), [`evpn-ping-ipv4-negative.txt`](evidence/evpn-ping-ipv4-negative.txt)
* [`evpn-fdb-notifications.txt`](evidence/evpn-fdb-notifications.txt)

### 5.3 Negative controls and instrumentation limits

The negative controls behaved as expected: missing self FDB caused flooding, missing flood destinations caused loss, incorrect VNI prevented delivery, stale MAC programming sent traffic to the old VTEP, FDB replacement restored forwarding, and duplicate flood append did not create duplicate replication.

The three `INFO` results are:

* **T12-flood-remove**: the FDB retained B's destination and removed C's, and the originator sent one frame (`A=1`). The receive capture at B was missed (`B=0 C=0`). This is not a full packet-capture assertion that B received the frame; it is an FDB plus originator-send observation.
* **T18-path**: after the MAC move, the FDB at A pointed to C and the `T18-after` TCP transfer was delivered. The A/B/C receive captures for this phase were all missed (`A=0 B=0 C=0`). Path selection is inferred from the FDB and application delivery, not from a packet capture.
* **T21-no-split-horizon**: VNI 200 was observed at C after B re-encapsulated a frame received from A. This is an informational observation that the Linux bridge has no automatic EVPN split-horizon rule. It is not a qualification of EVPN split-horizon correctness and is not counted as a passing dataplane assertion.

Some single-frame receive captures were missed by the capture process. This is an instrumentation limitation, not a dataplane failure. The harness does not claim a general absence of loops or general EVPN split-horizon correctness from this small topology.

## 6. FRRouting feasibility

### 6.1 Reference version

FRR 10.6.0 was announced on 2026-03-26 (GitHub tag `frr-10.6.0`, peeled commit `3fcbae55ef03cd1786aaa027668f92368fd877ef`) and its release notes claim comprehensive IPv6 VTEP support throughout EVPN. At the research date the maintained releases include 10.7.1 (2026-08-31), 10.6.2, 10.5.5, 10.4.5 and older lines. The source analysis below is pinned to 10.6.0. For a Phase II lab, use **10.6.2** (the maintained 10.6 line) or **10.7.1** after diffing the relevant paths; do not use a rolling branch.

### 6.2 Source-backed IPv6 VTEP path

| Function/file | Fact |
|---|---|
| `bgpd/bgp_evpn.c:1353–1358` | `evpn_zebra_install()` selects `IPADDR_V4` or `IPADDR_V6` from `NEXTHOP_FAMILY(pi->attr->mp_nexthop_len)` and copies `mp_nexthop_global` for IPv6 |
| `bgpd/bgp_evpn.c:1392` | type 3 install sends the flood control and remote VTEP to Zebra |
| `bgpd/bgp_evpn.c:5077–5170` | `process_type3_route()` accepts a 4- or 16-octet Originating Router's IP; the route length is 17 or 29 bytes |
| `bgpd/bgp_evpn_private.h:511` | `build_evpn_type3_prefix()` sets the IP length to 128 for IPv6 |
| `bgpd/bgp_evpn.c:7293` | for a v6 VTEP the loopback primary v6 address is used as the PIP/next hop; the BGP router ID remains the 32-bit identifier |
| `zebra/if_netlink.c:551–556` | reads `IFLA_VXLAN_LOCAL6` into `ipaddr_v6` |
| `zebra/zebra_vxlan.c:4450` | remote MAC/IP ZAPI handler parses an `ipaddr` VTEP |
| `zebra/rt_netlink.c:2474` | `NDA_DST` is sized by `family2addrsize(family)` (16 bytes for IPv6) |
| `zebra/rt_netlink.c:4305` | `NDA_VNI` is added for a VXLAN interface |
| `zebra/rt_netlink.c:4010–4031` | flood-list update: all-zero MAC, `NTF_SELF`, `NUD_NOARP|NUD_PERMANENT`, `NLM_F_APPEND` |
| `zebra/rt_netlink.c:4405–4430` | remote MAC: `NTF_MASTER|NTF_SELF`, `NUD_REACHABLE`, `NTF_EXT_LEARNED`; sticky adds `NTF_STICKY` and `NUD_NOARP` |
| `zebra/zebra_evpn_neigh.c:148–165` | remote neighbor install on an SVI with `NTF_EXT_LEARNED`; `dplane_rem_neigh_add()` uses `NUD_NOARP` |

The path is: BGP type 2/3 → `evpn_zebra_install()` / `bgp_zebra_send_remote_macip()` → Zebra VXLAN → `dplane_mac_add()`/`dplane_rem_neigh_add()` → `netlink_macfdb_update_ctx()`/`netlink_neigh_update_msg_encode()` → `RTM_NEWNEIGH` on the bridge port or SVI.

### 6.3 Kernel compatibility of the FRR contract

| FRR request | Target 4.14.54-UBNT | Result |
|---|---|---|
| Remote MAC: `NTF_MASTER|NTF_SELF|NTF_EXT_LEARNED`, `NUD_REACHABLE`, `NDA_LLADDR`, `NDA_DST` 16-byte | `rtnl_fdb_add()` dispatches master then self; `br_fdb_external_learn_add()`; `vxlan_fdb_add()` accepts `NUD_REACHABLE` | **Compatible** |
| Flood list: `NTF_SELF`, all-zero MAC, `NDA_DST`, `NUD_NOARP|NUD_PERMANENT`, append | `vxlan_fdb_add()` accepts because `NUD_PERMANENT` is set; `vxlan_fdb_append()` deduplicates | **Compatible** |
| Delete remote MAC / flood destination | `rtnl_fdb_del()` dispatches both; `vxlan_fdb_delete()` removes a single non-singular destination | **Compatible** |
| `NDA_VNI` | parsed by `vxlan_fdb_parse()` | **Compatible** |
| `NDA_PROTOCOL`, `NDA_FDB_EXT_ATTRS`, `NDA_EXT_FLAGS`, `NDA_NH_ID` | not defined in 4.14 UAPI; `nlmsg_parse()` stops at `NDA_MAX` and ignores them | **Ignored, not a basic blocker** |
| Sticky MAC: `NTF_STICKY` + `NUD_REACHABLE|NUD_NOARP` | `NTF_STICKY` absent; the state passes the bitmask test and the entry installs, but the flag is ignored | **Installs, not enforced**; gate sticky support at the control plane |
| Remote neighbor on SVI: `NUD_NOARP`, `NTF_EXT_LEARNED`, IPv6 `NDA_DST` | neighbor subsystem supports; bridge/SVI must exist | **Compatible in principle**, requires SVI architecture |
| `ndo_fdb_get` | absent; FRR normal paths use dump/notifications | **Not required for basic design** |
| VRF/L3VNI | VRF source present; `CONFIG_NET_VRF` disabled in shipped configuration | **Blocked until kernel rebuild**; no runtime test |
| SVD (`IFLA_VXLAN_COLLECT_METADATA`) | UAPI/source present; SVD behavior not qualified against FRR | **Unresolved; deferred** |

Partial-programming risk is real: a combined bridge+self request can leave the bridge entry if the VXLAN half fails. FRR's change path must be reconciled with kernel FDB dumps after failure, interface deletion and restart.

### 6.4 Build and resource requirements

FRR 10.6.0 requires **libyang >= 2.1.128** and libyang built with `ENABLE_LYD_PRIV=ON` (`configure.ac` around line 2090). It also uses json-c, libcap, libpcre2, readline and optional protobuf-c. EdgeOS 3.0.1 is Debian 9-era (`glibc 2.24`, MIPS32 little-endian) and does not provide a current libyang 2.x. A native port therefore needs a cross toolchain, libyang and all dependencies built for `mipsel`, plus packaging and init integration.

The ER-X has a dual-core 880 MHz MT7621, 256 MB DDR3 and 256 MB NAND. FRR's full daemon set (bgpd, zebra, libyang, vtysh, watchfrr, etc.) is not a realistic first target on that budget; even a bgpd+zebra-only build must be measured for RSS and flash. This is an **L** assessment until a MIPS build is measured. Source size or x86 binary size is not a substitute.

### 6.5 EdgeOS coexistence

EdgeOS owns kernel routing and interface state through its Quagga-family protocols and Vyatta/ubnt configuration layer. Adding FRR `bgpd` and `zebra` in the same network namespace creates two writers for routes, neighbors and FDB state. Without an explicit ownership boundary, route preference, FDB replacement and withdrawal can race, and a daemon restart can leave stale state. The target has no VRF to isolate a second routing instance. This is deferred as a future engineering decision; the research does not modify or replace the EdgeOS routing stack.

## 7. Embedded platform assessment

| Constraint | Finding | Evidence |
|---|---|---|
| CPU/ABI | MT7621, MIPS32_R2, little-endian (`mipsel`), 32-bit | Package architecture and module vermagic (`I`) |
| libc/userspace | Debian 9.13, glibc 2.24, Perl 5.24 | Firmware assessment (`I`) |
| Kernel interfaces | 4.14.54-UBNT; FDB/netlink contract above | Target source (`I`) |
| FRR dependencies | libyang >= 2.1.128, json-c, libcap, pcre2, readline | FRR 10.6.0 source (`I`) |
| Memory/storage | 256 MB DDR3 / 256 MB NAND; full FRR budget not measured | Platform datasheet (`L`); no target RSS measurement |
| Routing daemons | Existing EdgeOS Quagga-family stack; no VRF isolation | Platform knowledge (`L`), not runtime-inspected |

Options retained as alternatives (no selection):

* **A. Native FRR port.** FRR `bgpd` and `zebra` use their existing EVPN and FDB dataplane interfaces; no custom local agent is required. Highest dependency/build risk: libyang, a MIPS cross-build, RSS/flash, EdgeOS coexistence and daemon lifecycle all remain unmeasured.
* **B. Isolated FRR installation with ownership boundaries.** Better than A only if the EdgeOS routing daemons can be excluded from the VXLAN/FDB scope; the target has no VRF to isolate a second routing instance. Requires a configuration, packaging and lifecycle design.
* **C. External control plus a local netlink agent.** FRR remains off the ER-X; a small local agent owns only the VXLAN device, bridge and FDB intents for the selected VNIs. This preserves the EdgeOS routing stack, but it is not selected here. It creates substantial synchronization work:
  * local access-port MAC learning versus ownership of remote FDB state;
  * add/replace/delete notification handling and echo suppression between FRR, the agent and the kernel;
  * type 2/3 withdrawal, reconnect replay and startup ordering;
  * agent/FRR restart, full resynchronization and stale-entry cleanup;
  * partial `master self` programming failures, interface deletion/recreation and VNI-scope changes;
  * ageing, operator-added entries and dual writers with EdgeOS or a local operator.

  Each of these must be designed and tested before C can be considered an architecture, not just a lab wiring.
* **D. Targeted kernel/userspace backport.** The core L2 primitives already exist; backports would be for VRF, neighbor suppression or sticky enforcement, not for basic forwarding. High risk, not justified for Phase II/III.
* **E. No implementation on the existing platform.** The fallback if memory, coexistence or hardware qualification fails.

**No control-plane placement is selected.** The kernel dataplane result is independent of whether the control plane is native, isolated or external. Selection requires (1) a measured MIPS build and RSS/flash result, (2) an explicit EdgeOS/FRR/agent ownership boundary, and (3) a synchronization and failure-recovery design for the chosen path. The external-controller option must demonstrate the synchronization behavior above before it can replace the native or isolated-FRR alternatives.

## 8. Capability matrix

Status codes: **P** present in exact target source; **PC** present/conditional; **L** later kernel; **CU** kernel present but target CLI unverified; **U** unsupported; **?** unresolved. **CU is not a target-CLI pass:** the exact 3.0.1 `bridge` binary was never executed. Evidence: **I** implementation, **N6** IPv6-only namespace, **N** general namespace, **H** hardware, **L** inferred, **—** not exercised.

| Required capability | Contemporary Linux runtime | Exact EdgeOS 4.14.54 source | Target iproute2 | FRR dependency | Physical ER-X | Identified blocker | Next experiment |
|---|---|---|---|---|---|---|---|
| Multipoint VXLAN, no fixed remote | Works (N6) | **P** `vxlan_config_validate()` 2943–2971; `__vxlan_dev_create()` 3171 | v4.18 add path optional remote (CU) | Zebra/agent creates device | — | none for L2 | Phase II FRR |
| IPv6 VTEP local/underlay | Works (N6) | **P** `VXLAN_F_IPV6`; `udp_tunnel6_xmit_skb`; source lines 980, 1907, 2213 | `local6` (CU, firmware strings) | bgpd IPv6 peer + Zebra LOCAL6 | — | none for L2 | Phase III interop |
| Remote unicast MAC, IPv6 destination | Works (N6) | **P** `vxlan_fdb_parse()` 774; `vxlan_fdb_add()` 839; family check 864 | `bridge fdb ... dst` v4.18 (CU) | `netlink_macfdb_update_ctx()` | — | none for normal MAC | Phase II |
| All-zero MAC replication list | Works (N6) | **P** `vxlan_fdb_append()` 515; `vxlan_xmit()` 2315 | `append` v4.18 (CU) | flood update | — | none | Phase II |
| Multiple IPv6 flood destinations | Works (N6) | **P** `list_add_tail_rcu()` 539; per-rdst loop 2315 | same | same | — | none | Phase II |
| FDB replacement | Works (N6) | **P** `vxlan_fdb_replace()` 492; `NLM_F_REPLACE` 670 | `replace` (CU) | MAC update | — | none | Phase II |
| FDB withdrawal | Works (N6) | **P** `vxlan_fdb_delete()` 909; per-dst 875 | `del ... dst` (CU) | MAC/flood delete | — | none | Phase II |
| External learning flag | Works (N6) | **P** `NTF_EXT_LEARNED`; ageing skip 2356 | `extern_learn` v4.18 (CU) | remote MAC | — | exact 3.0.1 `bridge` unverified | Phase II |
| FDB notifications | Works (N6) | **P** `vxlan_fdb_notify()` 356; `fdb_notify()` 680 | `bridge monitor` (CU) | Zebra listener | — | none | Phase II |
| Bridge/VXLAN learning independence | Works (N6) | **P** `VXLAN_F_LEARN` vs `BR_LEARNING` | `nolearning`, `learning off` | control-plane ownership | — | none | Phase II |
| MAC mobility dataplane | Works (N6) | **P** replace/withdraw; no BGP procedure | `bridge fdb` (CU) | type 2 + mobility community | — | control plane not tested | Phase II |
| IPv6 neighbor programming | Works (N6) | **P** neighbor subsystem; `NUD_NOARP`/`NTF_EXT_LEARNED` | `ip -6 neigh` (CU) | remote neighbor on SVI | — | SVI required for suppression | Phase II/VI |
| Optional neighbor suppression | Not exercised | **U** bridge-port suppression; `IFLA_BRPORT_NEIGH_SUPPRESS` enum but no bridge handler; neighbor subsystem/IPv6 entries themselves are present | `neigh_suppress` may be sent/ignored; CLI unqualified | FRR SVI mechanism untested | — | no bridge suppression feature; SVI design | future |
| VRF for future L3VNI | Not exercised | **PC** VRF implementation present in source; `CONFIG_NET_VRF` disabled in shipped configuration | n/a | L3VNI/IRB | — | shipped kernel rebuild; no VRF runtime test | Phase VI |
| Sticky MAC | Not exercised | **U** sticky enforcement; `NTF_STICKY` absent; entry installs with `NUD_REACHABLE|NUD_NOARP` but may migrate | n/a | FRR sticky path | — | move protection not enforced | future/control-plane gate |
| Single VXLAN device (SVD) | Not exercised | **?** `COLLECT_METADATA` present; SVD not qualified | `collect_metadata` (CU) | FRR SVD | — | deferred by architecture | future |
| Underlay IPv6 multicast | Not exercised | **P** IPv6 multicast socket join in `vxlan_igmp_join()` | `group6` (CU) | optional; not used | — | prefers HER | optional |
| Hardware offload | Not exercised | **U** not claimed | n/a | n/a | — | deferred | Phase V |

## 9. Limitations and unresolved questions

* No physical ER-X execution for this EVPN research; the earlier v0.3.0 hardware session did not exercise EVPN. No module load, MIPS timing or hardware FDB/ND behavior was measured. All target kernel claims are source-level.
* The exact 3.0.1 `bridge` binary and its FDB IPv6/`extern_learn` parser were not executed; the source lineage and `ip` strings are strong but not target CLI qualification. `CU` in the matrix means kernel support plus unverified CLI, not a pass.
* The 4.14 target kernel was not run in a namespace. The 6.8 runtime is a reference, not a target runtime. The target's `vxlan.c` is byte-identical to upstream 4.14.54, but dependent subsystems (bridge, neighbor, ip6 output) have vendor deltas.
* FRR was not built for `mipsel` and no RSS/flash measurement exists. Native FRR feasibility remains an engineering estimate, not a measured result.
* EdgeOS daemon ownership was assessed from platform knowledge and source context, not from an authorized production inspection.
* Sticky-MAC enforcement, SVD, VRF runtime, neighbor suppression and hardware offload are not qualified. The VRF source exists but is disabled in the shipped configuration; the sticky entry can install but its move protection is absent; neighbor suppression lacks the bridge-port handler.
* A single-frame capture can be missed by the harness; reported zeros in supporting captures are not treated as proof of absence when the originator/FDB/application evidence is positive.
* The small topology does not establish general loop freedom or EVPN split-horizon correctness. The two-VXLAN-port probe only demonstrates that the Linux bridge has no automatic EVPN split-horizon rule.
* No control-plane placement (native FRR, isolated FRR, or external control plus local agent) has been selected or measured on the ER-X. The external-controller synchronization design is open.

## 10. Recommendation and continuation

**Proceed with Phase II and a limited Phase III.** Do not start Phase IV/V/VI implementation yet.

Initial **dataplane** architecture (control-plane placement remains open):

* one traditional VXLAN device per L2VNI;
* one bridge per L2VNI;
* IPv6 local VTEP address, no fixed remote, no underlay multicast group;
* head-end replication through the all-zero FDB entry;
* an EVPN type 2/3 control plane; the local programming path depends on the placement alternative;
* single-homed endpoints;
* one control-plane implementation.

Native FRR, isolated FRR and external control with a local agent remain alternatives. The ER-X selection gate is a measured MIPS build and RSS/flash result, an explicit EdgeOS ownership boundary, and a demonstrated synchronization/failure-recovery design for the selected option. The external-controller option additionally requires the local-MAC-learning, notification, withdrawal, reconnect, restart and partial-programming work listed in section 7.

Phase II should add a pinned FRR 10.6.2 (or 10.7.1 after diff) lab with three VTEPs, an IPv6 BGP session, type 3 flood-list construction, type 2 MAC installation/withdrawal, MAC mobility, restart and partial-failure reconciliation. It should measure the placement alternatives rather than treating one as decided. Phase III should repeat against an external Linux/FRR VTEP and capture the outer IPv6 next hop, VNI and type 2/3 fields. Phase V physical qualification remains separately authorized.

Deferred: symmetric IRB, L3VNIs, type 5, anycast gateways, EVPN multihoming, single-VXLAN-device architecture and hardware offload.

## 11. Reproduction and repository state

* Base commit: `9414cd1e71f4923a6b784e888134aa1f9eedd0ba`.
* Branch: `research/evpn-kernel-capabilities`.
* Harness: `test/research/vxlan-multipoint.sh`; `bash -n` and `shellcheck -S warning` clean.
* Baseline `bash test/run.sh`: 376 checks, all passing.
* Research run: 36 PASS, 0 FAIL, 3 INFO; evidence in `docs/research/evidence/evpn-*`.
* No product userspace, template, installer, package, kernel-module, CI or release file changed.
* `crane.txt` preserved untracked.
* Branch is pushed for review; not merged. No tag or release created.

## 12. References

Standards:

* RFC 7348, *Virtual eXtensible Local Area Network (VXLAN)*, §4–§5.
* RFC 7432, *BGP MPLS-Based Ethernet VPN*, §6, §7.2, §7.3, §7.9, §9.2, §11.1–§11.2, §12, §15; verified errata 5554.
* RFC 8365, *A Network Virtualization Overlay Solution Using Ethernet VPN (EVPN)*, §5.1.1–§5.1.3.
* RFC 4760, *Multiprotocol Extensions for BGP-4*, §3.
* RFC 8950, *Advertising IPv4 Network Layer Reachability Information with an IPv6 Next Hop* (context; not EVPN-specific).
* RFC 9161, *Operational Aspects of Proxy ARP/ND in Ethernet Virtual Private Networks*.
* RFC 9135, *Integrated Routing and Bridging in EVPN*; RFC 9136, *IP Prefix Advertisement in EVPN* (future context).
* RFC 4364, *BGP/MPLS IP Virtual Private Networks (VPNs)*, §4.2; RFC 6286, *Autonomous-System-Wide Unique BGP Identifier for BGP-4*, §2.1.

Source and history:

* Vendor kernel `kernel_5753457-g001c7c22e530.tgz`, Linux 4.14.54-UBNT; `drivers/net/vxlan.c` byte-identical to upstream stable v4.14.54; hashes in [`evidence/evpn-target-facts.txt`](evidence/evpn-target-facts.txt).
* Vendor GPL archive `ubnt-platform_0.1.18+t5753458.er.3.0.0.rc.9.7989d4f0.tar.gz`, `iproute2-4.18` source.
* FRR 10.6.0, tag `frr-10.6.0`, commit `3fcbae55ef03cd1786aaa027668f92368fd877ef`.
* Linux commits `e4c7ed415387`, `58e4c767046a`, `bc7892ba3999`, `906dc186e020`, `e277de5f3f7d`, `b1be00a6c39f`, `7bda701e0123`, `def499c929a7`, `efb5f68f3299`, `3ad7a4b141eb`, `49f810f00fa3`, `474c3c896ff2`, `0ec566aacc26`, `aab8cc3630e3`.
* Repository: `docs/architecture.md`, `docs/deployment.md`, `docs/address-family-support-matrix.md`, `docs/ipv6-only-qualification.md`, `docs/engineering-backlog.md`, `docs/issue-3-ipv6-assessment.md`, `docs/research/vxlan-pmtud.md`.

## 13. Phase II/III update (2026-11-29)

Phase II and a limited Phase III were executed on branch `research/ipv6-evpn-reference`, base `main`
`0732df8`. The complete record is [`evpn-reference-fabric.md`](evpn-reference-fabric.md); the
namespace evidence is in [`evidence/evpn-reference/`](evidence/evpn-reference/), the independent
GoBGP control in [`evidence/evpn-interop/`](evidence/evpn-interop/), and the MIPS spike in
[`evidence/evpn-mips/`](evidence/evpn-mips/).

Actual FRR 10.7.1 operations observed with `strace` on the Zebra netlink socket refine this record's
FRR dependency column:

| Operation | Actual FRR 10.7.1 request | Target 4.14.54-UBNT interpretation |
|---|---|---|
| HER flood append | `RTM_NEWNEIGH`, `NLM_F_APPEND`, all-zero MAC, `NUD_NOARP|NUD_PERMANENT`, `NTF_SELF`, IPv6 `NDA_DST`, `NDA_SRC_VNI=100` | `vxlan_fdb_parse()` reads `NDA_SRC_VNI`; `vxlan_fdb_append()` accepts the state; `NDA_VNI` is not sent, the device VNI supplies the remote VNI |
| Remote MAC replace | `RTM_NEWNEIGH`, `NLM_F_REPLACE`, `NUD_REACHABLE`, `NTF_SELF|NTF_MASTER|NTF_EXT_LEARNED`, IPv6 `NDA_DST`, `NDA_SRC_VNI`, `NDA_MASTER` | `br_fdb_external_learn_add()` and `vxlan_fdb_replace()`; `NDA_MASTER` is defined but not read by `rtnl_fdb_add()`; still compatible |
| Withdrawal | `RTM_DELNEIGH` with the same address/VNI attributes | `rtnl_fdb_del()` / `vxlan_fdb_delete()`; compatible |
| `NDA_PROTOCOL` | Present (value 12 in FRR's newer UAPI header) | Not defined in 4.14 (`NDA_MAX=11`); ignored by `nlmsg_parse()` |
| `NDA_NH_ID`, `NDA_FDB_EXT_ATTRS`, `NDA_EXT_FLAGS` | Not used by these operations | Would be above 4.14 `NDA_MAX`; ignored |

The namespace fabric produced type 3 and type 2 routes with IPv6 VTEP next hops, dynamic all-zero
flood lists, remote MAC installs, IPv6 ND, known unicast, TCP, UDP, broadcast, unknown unicast,
multicast, VNI isolation, VTEP arrival/withdrawal, MAC mobility, and bgpd restart. Reference result:
**38 PASS, 0 FAIL, 2 INFO**. The two INFO entries are observations (absence of a graceful-restart
capability and x86_64 resource data), not passes.

The FRR VTEPs' own type 2 routes were MAC-only; the GoBGP interoperability control used a MAC/IP type 2,
which FRR imported. This proves import of a MAC/IP route, not FRR's own MAC/IP origination or ARP/ND
synchronization. The GoBGP 3.37.0 control exchanged type 2/3 routes bidirectionally with FRR; FRR
imported them and its Zebra programmed the FDB. VTEP D's dataplane was plain Linux with manual FDB
entries. Result: **19 PASS, 0 FAIL,
1 INFO**. The INFO entry is the independence statement, not a pass. This is not a full independent VTEP
implementation.

The bounded MIPS spike cross-built pcre2, json-c and libyang 3.13.6 for `mipsel-linux-gnu`/glibc 2.24
and configured FRR 10.7.1 out-of-tree. It stopped at an upstream build dependency: with
`--disable-vtysh`, `lib/vty.c` still references `VTYSH_READ/WRITE/SERV` and `vtysh_flush` is undefined.
Enabling vtysh requires cross-building readline/ncurses. No FRR daemon binary, qemu load or target-kernel
evidence was produced. This is a build-system blocker, not an instruction-set/ABI/glibc failure.

The external-interface assessment found that FPM/`dplane_fpm_nl` exports L2 FDB/MAC state but accepts
only `RTM_NEWROUTE` inbound, `fpm.proto` is route-only, the dplane provider API is in-process, and ZAPI
is an internal protocol requiring a custom client. Within the investigated FRR 10.7.1 interfaces,
option C is not viable without a custom local agent (option D); this is scoped to those interfaces and
versions, not a claim that every possible external architecture is impossible. Native/isolated FRR
remains the smallest maintainable architecture if the MIPS build and EdgeOS ownership boundary are
resolved. The roadmap identifies native MIPS FRR execution and resource characterization as the next
research milestone.

These are later results and do not rewrite the Phase I claims above. All target-kernel statements remain
source-level (**I**); no ER-X hardware or 4.14 runtime was used.
