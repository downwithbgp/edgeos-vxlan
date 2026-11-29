# VXLAN routed-underlay PMTUD, fragmentation and ICMPv6 Packet Too Big

**Task:** ENG-IPV6-09
**Status:** final research record; findings accepted; no product code change
**Base commit:** `c2c557a1b17bb71d17f18ce762f0d7b692b25997` (`main`, 2026-11-28)
**Research branch:** `research/vxlan-pmtud`
**Target platform:** EdgeRouter X / ER-e50, EdgeOS 3.0.1, Linux `4.14.54-UBNT`, MIPS little-endian
**Runtime evidence:** general Linux network namespaces on `6.8.0-149-generic` (evidence class **N**, not EdgeOS and not hardware)
**Target evidence:** source analysis of the vendor GPL kernel and upstream stable comparisons (evidence class **I/L**; no **H**)
**Baseline:** `bash test/run.sh` — 376 checks, all passing before and after this work

This document records an experiment-led investigation, not a proposed product change. The
reproduction harness is [`test/research/vxlan-pmtud.sh`](../../test/research/vxlan-pmtud.sh).
Representative packet excerpts are in [`evidence/`](evidence/).

---

## 1. Executive summary

The implementation is a fixed-remote Linux VXLAN dataplane. Its userspace MTU handling is
correct: the VXLAN netdev MTU is the maximum inner IP packet, the documented defaults are 1430
bytes over a 1500-byte IPv6 path and 1450 bytes over a 1500-byte IPv4 path, and an explicit `mtu`
is authoritative. The work did **not** find a project userspace or project kernel-module defect.

The substantive finding is in the kernel dataplane on the supported 4.14 lineage:

1. **A routed IPv6 VXLAN drop at an intermediate underlay MTU does not, on the first oversized
   packet, produce an ICMPv6 Packet Too Big (PTB) for the inner sender.** The transit router
   returns PTB to the VTEP. The VTEP installs an outer route exception and, on a later VXLAN
   transmit, an inner route exception. The packet that discovered the lower MTU is already gone.
   The VTEP's attempt to fragment the outer forwarded packet is refused (forwarded IPv6 packets
   are not source-fragmented here), and the resulting PTB is addressed to the VTEP's own outer
   source, not to the inner sender. A single oversized UDP or ICMPv6 datagram therefore
   blackholes. TCP can recover when later packets trigger an inner PTB and reduce MSS; that
   recovery was observed on the 6.8 comparison kernel, but is not established for 4.14 without
   hardware confirmation.
2. **The target 4.14 VXLAN has no directly-bridged ICMP/ICMPv6 reply.** A bridged overlay
   forwards Ethernet and has no inner IP route to use for endpoint PMTUD. Linux gained
   `skb_tunnel_check_pmtu()` in v4.20 and the directly-bridged reply in v5.9; the target predates
   both. A bridged VXLAN on 4.14 must therefore be sized statically for the underlay.
3. **A 1280-byte IPv6 underlay cannot carry a full 1280-byte inner IPv6 packet through standard
   VXLAN.** The 70-byte IPv6 encapsulation overhead leaves 1210 bytes; RFC 8200 requires every
   IPv6 link to support at least 1280 and RFC 8201 forbids reducing PMTU below 1280. The 4.14
   source clamps a below-1280 candidate to 1280; the 6.8 comparison kernel rejects it and installs
   no exception. In the 6.8 run, packets between 1211 and 1280 bytes were sent and blackholed;
   target 4.14 behavior in that range still requires hardware confirmation. Configuring an IPv6
   VXLAN MTU of 1210 is not a valid solution. The underlay must be at least 1350 bytes for a
   1280-byte inner IPv6 packet; 1500 is the recommended design point.
4. **An IPv4 underlay behaves differently because fixed-remote VXLAN uses outer DF=0.** An
   intermediate transit router fragmented a 1500-byte outer VXLAN packet into 1444+76-byte IPv4
   fragments; the traffic passed without PMTUD. RFC 7348 permits intermediate-router
   fragmentation, but this is not a PMTUD mechanism and should not be confused with one.
5. **No project fix is justified by this evidence.** The target defect, where one exists, is in
   upstream 4.14 behavior (and routed behavior is still observable on 6.8), not in the unmodified
   project module. The actionable result is documentation of the deployment constraints and a
   hardware qualification procedure; kernel backports or product edits require separate
   maintainer authorization.

The key observation is not “VXLAN is broken”. It is that **outer PMTU discovery is not the same
thing as inner PMTU delivery**. On this kernel, the VTEP learns the outer PMTU, but an inner
sender may not learn it from the packet that caused the discovery.

### 1.1 Evidence boundary

This record deliberately separates three kinds of evidence:

* **N (runtime):** the matrix and packet captures were produced by general Linux network
  namespaces on `6.8.0-149-generic`. They establish behavior of that contemporary kernel and its
  VM/veth dataplane; they are not EdgeOS, not the MIPS kernel and not hardware.
* **I/L (source-derived):** statements about the supported vendor `4.14.54-UBNT` kernel come from
  the vendor GPL source and upstream stable comparison. They are expectations for the target,
  not a substitute for executing it.
* **H (hardware):** none. No physical ER-X was accessed. The physical qualification procedure in
  §10 is proposed, not executed.

The byte identity of `drivers/net/vxlan.c` is a strong source-lineage fact, but it is **not** proof
that every dependent networking subsystem behaves identically. The vendor tree differs from
upstream in `net/ipv6/ip6_output.c` and `net/ipv6/route.c`, the target is 4.14.54-UBNT while the
runtime experiments are 6.8, and the MIPS module was not rebuilt in this session. PMTU behavior is
a property of the whole stack; the 6.8 observations are used only for 6.8 claims.

---

## 2. What was examined

The baseline followed the repository's engineering rules:

* `AGENTS.md`, `CONTRIBUTING.md`, `docs/engineering-backlog.md`, `docs/architecture.md`,
  `docs/address-family-support-matrix.md`, `docs/deployment.md`, `docs/kernel-provenance.md`,
  `docs/ipv6-only-qualification.md` and the namespace tests.
* The vendor GPL source archive `GPL.mtk.v3.0.0-rc.9.5753457.tar.bz2` and its kernel source
  `source/kernel_5753457-g001c7c22e530.tgz` (Linux 4.14.54 plus the vendor `-UBNT` localversion).
* The packaged `vxlan.ko` and `udp_tunnel.ko` metadata and the CVE-2022-50405 UDP-tunnel backport.
* Upstream stable v4.14.54 and contemporary v6.8/v6.12 source for the VXLAN, UDP-tunnel, IPv6
  output/ICMP/route and IPv4 output/ICMP paths.
* `test/ipv6-only-netns.sh`, `test/integration-netns.sh`, the support matrix and the existing
  local-MTU assertions.

`crane.txt` was left untouched and untracked, as required.

---

## 3. Standards analysis

Primary texts were fetched from the RFC Editor. Status and update relations were checked against
the IETF Datatracker on 2026-11-28. The RFC Editor errata interface is client-side only and did
not return a machine-readable record set in this environment; no erratum was used to override any
base text, and the Datatracker document relations show no update relation for RFC 7348. This is a
statement about what was checked, not a claim that no erratum exists.

| RFC | Status | Relevant use |
|---|---|---|
| RFC 7348 (VXLAN) | Informational | §4.3: VTEPs MUST NOT fragment VXLAN packets; intermediate routers may fragment; destination VTEP MAY silently discard fragments; underlay MTU sizing is RECOMMENDED; PMTUD MAY be used. It is the base VXLAN encapsulation document and remains current; no published RFC updates §4.3. |
| RFC 8200 (IPv6) | Internet Standard (STD 86), obsoletes RFC 2460, updated by RFC 9673 | Every IPv6 link has a minimum MTU of 1280; links that cannot carry 1280 must fragment/reassemble below IPv6; 1500 is recommended to accommodate tunnels; IPv6 fragmentation is source-only and discouraged where the sender can adjust to PMTU. |
| RFC 8201 (IPv6 PMTUD) | Internet Standard (STD 87), obsoletes RFC 1981 | PTB must be validated; a PTB reporting less than 1280 must be discarded; the estimate must not be reduced below 1280; decreases must be detected quickly; increases must be probed infrequently (not less than 5 minutes, recommended 10 minutes). |
| RFC 4443 (ICMPv6) | Internet Standard, updated by RFC 4884 | §3.2: a router MUST send PTB when it cannot forward because the packet exceeds the outgoing link MTU; the MTU field is the next-hop MTU; the quoting rules are in §2.4. PTB is exempt from the multicast error-origination prohibition but remains subject to the other §2.4 rules and rate limiting. |
| RFC 1191 (IPv4 PMTUD) | Draft Standard | DF-based PMTUD; an IPv4 router that cannot forward a DF packet must return ICMP Fragmentation Needed with the next-hop MTU; hosts converge and detect increases only at infrequent intervals. |
| RFC 4459 (MTU in tunnels) | Informational | Frames the tunnel MTU problem; §3.2 describes the tunnel endpoint's two functions: adjust the tunnel MTU after an outer PTB, and originate a PTB to the inner source. Endpoint fragmentation/reassembly is possible but costly. |
| RFC 8899 (DPLPMTUD) | Proposed Standard, updates RFC 4821/4960/6951/8085/8261 | Datagram-layer PMTUD for transports that can probe and react without relying on ICMP; identifies PTB filtering, rate limiting and tunnel-ingress translation as failure modes. It supplements, not replaces, IP-layer PMTUD. |
| RFC 8900 (Fragmentation) | BCP 230 | Fragmentation is fragile; new protocols/applications SHOULD NOT depend on it; operators should avoid it. It defers tunnel specifics to RFC 4459 and makes no additional IP-in-IP tunnel recommendation. |

### 3.1 What a VTEP is required to do

RFC 7348 §4.3 is explicit: **a VTEP MUST NOT fragment VXLAN packets**. Intermediate routers may
fragment encapsulated VXLAN packets, and the destination VTEP MAY silently discard such fragments.
The same paragraph RECOMMENDS sizing the underlay MTUs to accommodate encapsulation and says PMTUD
MAY be used. RFC 7348 is Informational, so this “MUST NOT” is a protocol-specification requirement,
not IETF Standards-Track normative language; it is nevertheless the behavior the implementation
should follow and the project documents.

The outer IP stack adds its own rules. An IPv6 router that cannot forward a packet because of the
next-hop MTU must send PTB (RFC 4443 §3.2). An IPv6 source must not send packets larger than the
path MTU and is the only entity permitted to fragment IPv6 packets (RFC 8200 §4.5/§5). A VTEP that
drops an inner packet it cannot encapsulate is, for a routed overlay, the forwarding router for
that inner packet; the RFC 4443/4459 question is whether it returns a meaningful PTB to the inner
source.

### 3.2 What is optional

* Outer PMTUD, PLPMTUD and route-exception handling are implementation choices; RFC 7348 says
  PMTUD MAY be used.
* Reassembly of outer fragments at the destination VTEP is optional in the sense that RFC 7348
  allows the VTEP to discard fragments; discarding them is not a correctness property to rely on.
* Synthesis of an inner ICMP error at a transparent L2 VTEP is not specified by RFC 7348. It is an
  implementation technique (modern Linux does it for directly bridged IP packets) and needs the
  RFC 4443 §2.4 checks.
* Probing for a PMTU increase is optional and constrained (RFC 8201 §4; RFC 1191 §6.3).

### 3.3 Who owns inner PMTUD

The inner endpoints own end-to-end PMTUD. The VTEP's job is to give them a usable path: either the
overlay path is sized so that inner packets fit the outer path, or the VTEP translates the outer
PMTU signal into an inner signal that the endpoints can act on. RFC 4459 §3.2 states the tunnel
endpoint's “host behaviour”: adjust the tunnel MTU and originate a PTB to the source of the
encapsulated packet, immediately or on the next packet. RFC 8899 identifies the same translation
as necessary when PTB messages would otherwise stop at the tunnel ingress.

RFC 7348's statement that intermediate routers may fragment and the destination VTEP may discard
is not a license for a VTEP to rely on outer fragmentation. It is a warning about what may happen
to encapsulated packets in a network that is not sized for them.

### 3.4 Routed versus transparent L2

* **Routed overlay termination.** The VTEP has an inner IP forwarding role and a route back to the
  inner source. It can legitimately generate an inner PTB when it cannot forward the inner packet,
  provided the resulting inner MTU is valid (IPv6: not below 1280) and the RFC 4443 §2.4
  origination rules are met. The VTEP must associate the outer PTB with the correct tunnel and
  inner flow; an outer PTB quotes the outer packet, not an arbitrary inner packet.
* **Transparent L2 overlay.** The VTEP forwards an Ethernet frame; there is no inner IP identity
  or route at the VTEP. Synthesising an inner ICMP error is not defined by RFC 7348 and cannot use
  the ordinary IP forwarding path. It is possible to build the error from the bridged IP payload
  and return it on the ingress interface (modern Linux's directly-bridged helper does this), but
  that is implementation-specific behavior, not a VTEP requirement.
* **Outer PTB to inner ICMP.** Legitimate when the VTEP is the inner packet's forwarding node (or
  can otherwise identify the inner source and a return path), the inner packet is not itself an
  ICMP error, the source identifies a single node, and the resulting inner MTU is valid. The outer
  PTB alone is not sufficient: it must be validated and mapped to the tunnel/inner flow, and the
  generated error must quote as much of the inner packet as RFC 4443 permits without exceeding the
  IPv6 minimum MTU.

### 3.5 Permissible fragmentation and the IPv6 minimum link MTU

For standard untagged Ethernet VXLAN the overhead is 70 bytes over IPv6 and 50 bytes over IPv4:

| Component | IPv6 underlay | IPv4 underlay |
|---|---:|---:|
| Outer IP header | 40 | 20 |
| UDP header | 8 | 8 |
| VXLAN header | 8 | 8 |
| Inner Ethernet header | 14 | 14 |
| **Total** | **70** | **50** |

The inner IP packet must fit in `underlay PMTU - overhead`.

The 70-byte and 50-byte budgets assume one untagged outer Ethernet header, no outer 802.1Q tag,
no PPPoE/IPsec/MPLS or other additional encapsulation, no IPv4 options, no IPv6 extension headers,
one inner Ethernet header, and no inner 802.1Q tag. Each outer or inner VLAN tag adds 4 bytes; a
PPPoE path whose MTU is already 1492 has already accounted for its own 8 bytes. These are
ordinary-VXLAN budgets, not universal constants.

* **Outer IPv6.** Routers do not fragment; only the source may fragment. RFC 7348 says the VTEP
  must not fragment, so a conformant VTEP must not source-fragment the outer IPv6 packet either.
  If the outer packet is too large, the correct outcomes are outer PMTUD plus inner signalling, or
  deliberate underlay MTU sizing.
* **Outer IPv4.** Intermediate routers may fragment when DF=0, which RFC 7348 permits. The VTEP
  itself must not fragment. A fixed-remote Linux VXLAN uses DF=0 unless tunnel metadata requests
  DF; this makes intermediate fragmentation the observed fallback.
* **Inner IPv4.** Routers may fragment if DF=0; the inner source may also fragment.
* **Inner IPv6.** Source-only; discouraged where the sender can adjust to PMTU.
* **IPv6 minimum.** Every IPv6 link, including the overlay link, must support 1280 bytes. A
  1280-byte underlay leaves 1210 bytes after VXLAN, which is below the minimum. RFC 8201 §4 says a
  node must not reduce its estimate below 1280 and must discard PTB messages reporting less than
  1280. The 4.14 source clamps a below-minimum candidate to 1280; the 6.8 comparison kernel
  rejects it and leaves no exception. Either way there is no valid 1210-byte IPv6 overlay link,
  so a 1210 MTU is not a solution. A 1280-byte inner IPv6 packet needs an underlay of at least
  1350 bytes (and 1500 is recommended to leave room for additional headers). This statement is
  scoped to ordinary, unfragmented VXLAN carriage of Ethernet/IPv6. It does not qualify jumbo
  underlays, alternative encapsulations, or deliberate lower-layer fragmentation; those are
  outside the supported project scope and would need a separate design.

---

## 4. Kernel lineage and packet paths

### 4.1 Exact target lineage

The vendor GPL archive is `GPL.mtk.v3.0.0-rc.9.5753457.tar.bz2`, SHA-256
`4f2ba6fd6b8655582e9090bbc1da96c656cd46841992376811a014970b149fb9`. The relevant kernel source is
`source/kernel_5753457-g001c7c22e530.tgz`, Linux `4.14.54`, localversion `-UBNT`, built with
`CONFIG_VXLAN=m`, `CONFIG_NET_UDP_TUNNEL=m`, no `CONFIG_MODVERSIONS`.

The vendor `drivers/net/vxlan.c` has SHA-256
`161c0e8411d529473360d4f91e7c315d4466de3837c68fe58845b07cf75e8b02` and is **byte-identical** to
upstream stable v4.14.54 (`gregkh/linux` tag `v4.14.54`). The extracted files relevant to this
investigation are also byte-identical: `net/ipv6/ip6_udp_tunnel.c`, `net/ipv6/icmp.c`,
`net/ipv6/udp.c`, `net/ipv4/ip_tunnel_core.c`, `include/net/dst.h` and `include/net/ip_tunnels.h`.
The vendor deltas in `net/ipv6/ip6_output.c` and `net/ipv6/route.c` are link-filter/policy-fail
additions and the relocation of `ip6_dst_mtu_forward` into a header; none changes the VXLAN PMTU
logic. The packaged `vxlan.ko` reports `vermagic: 4.14.54-UBNT SMP mod_unload MIPS32_R2 32BIT`,
depends on `udp_tunnel,ip6_udp_tunnel`, and has SHA-256
`7c346342bf00202820e8581bfdfc28851add052d2b0e5dde1560819f90bf82b6`. The packaged `udp_tunnel.ko`
is the vendor module plus the documented CVE-2022-50405 `synchronize_rcu()` backport; its SHA-256
is `6d58ee597d8ae50898efe90ec61a4803ae4f0549f29fba9c4132ca92260405cc`.

This establishes the source-level lineage strongly. The identity claim is limited to the listed
files: it does not prove that every dependent networking subsystem is identical. The vendor tree
has non-trivial deltas in `net/ipv6/ip6_output.c` and `net/ipv6/route.c`, the 6.8 runtime is a
different kernel, and the MIPS `vxlan.ko` was not rebuilt in this session. The module binary is
treated as the documented build of the identical VXLAN source; the target runtime remains a
qualification item, and the 6.8 experiments are not a substitute for it.

### 4.2 Transmit path in 4.14.54

The relevant 4.14.54 source paths are:

* `drivers/net/vxlan.c:2047` `vxlan_xmit_one()`.
* `drivers/net/vxlan.c:1907` `vxlan6_get_route()`; route lookup or per-rdst `dst_cache`.
* `drivers/net/vxlan.c:2199-2203`:
  ```c
  if (skb_dst(skb)) {
      int mtu = dst_mtu(ndst) - VXLAN6_HEADROOM;
      skb_dst_update_pmtu(skb, mtu);
  }
  ```
  `VXLAN6_HEADROOM` is 70 bytes and `VXLAN_HEADROOM` is 50 bytes
  (`include/net/vxlan.h:320,322`).
* `net/ipv6/ip6_udp_tunnel.c:72` `udp_tunnel6_xmit_skb()` pushes UDP, sets `skb_dst(skb)` to the
  outer destination, and calls `ip6tunnel_xmit()`.
* `net/ipv6/ip6_output.c:131` `ip6_finish_output()`:
  ```c
  if ((skb->len > ip6_skb_dst_mtu(skb) && !skb_is_gso(skb)) || ...)
      return ip6_fragment(net, sk, skb, ip6_finish_output2);
  ```
* `net/ipv6/ip6_output.c:584-611` `ip6_fragment()` refuses when
  `!skb->ignore_df && skb->len > mtu` and goes to `fail_toobig`, which calls
  `icmpv6_send(skb, ICMPV6_PKT_TOOBIG, 0, mtu)`. In the VXLAN IPv6 branch,
  `vxlan_xmit_one()` calls `skb_scrub_packet()` at `drivers/net/vxlan.c:2207` before
  `vxlan_build_skb()`, and `skb_scrub_packet()` sets `skb->ignore_df = 0`
  (`net/core/skbuff.c:4854`); independently, the v6 encapsulation path never sets `ignore_df`.
  A forwarded inner packet is therefore not eligible for outer source fragmentation.
* `net/ipv6/ip6_output.c:404` `ip6_forward()` checks the inner packet against
  `ip6_dst_mtu_forward(dst)` at line 528 before the VXLAN transmit. In 4.14 that helper
  (`include/net/ip6_route.h:256-275`) uses a locked `RTAX_MTU` metric or the egress interface's
  `cnf.mtu6`; it does not simply take a PMTU exception. The 6.8 counterpart is
  `ip6_dst_mtu_maybe_forward()` (`include/net/ip6_route.h:318-339`) and `ip6_forward()` at
  `net/ipv6/ip6_output.c:633`; its locked-metric branch has the same shape. The 6.8 runtime
  emits an inner PTB 1330 for the later probe in m02 (and an inner PTB 1380 reaches the endpoint
  during the 1450 TCP run), so the exception is visible to its forwarding check in practice. The
  exact lock state that makes that happen was not instrumented; this is a residual uncertainty,
  not proof of 4.14 behavior.

The inner route exception is installed by `skb_dst_update_pmtu()` via
`ip6_rt_update_pmtu()`/`__ip6_rt_update_pmtu()` (`net/ipv6/route.c:1502-1553`) when the VXLAN
transmit sees the outer route MTU. That happens **after** the forwarding MTU check for the current
packet. The outer destination route and the inner destination route are separate; the outer route
is learned from the transit router's PTB through `ip6_update_pmtu()`
(`net/ipv6/route.c:1555`), called from the ICMPv6 error handler (`net/ipv6/icmp.c:86-103`).

For IPv4, `vxlan_xmit_one()` uses `dst_mtu(ndst) - VXLAN_HEADROOM` and
`udp_tunnel_xmit_skb(... df ...)` with `df=0` for a fixed remote; `iptunnel_xmit()`
(`net/ipv4/ip_tunnel_core.c:59`) calls `ip_local_out()`, and `ip_finish_output()`
(`net/ipv4/ip_output.c:292`) reaches `ip_fragment()` (`:539`) when the packet exceeds the MTU.
IPv4 fragmentation does not require `ignore_df` when DF=0.

### 4.3 Receive path in 4.14.54

`icmpv6_rcv()` (`net/ipv6/icmp.c:807`) handles PTB in the error-notification path
(`:865-883`): it validates and pulls enough of the quoted packet, calls `icmpv6_notify()`, and the
ICMPv6 protocol error handler `icmpv6_err()` calls
`ip6_update_pmtu(skb, net, info, 0, 0, ...)`. In 4.14, `__ip6_rt_update_pmtu()` rejects a
locked metric, clamps the value to at least `IPV6_MIN_MTU` (1280), inserts or updates a route
exception, and leaves it to expire after `net.ipv6.route.mtu_expires` (default 600 seconds). The
6.8 comparison differs: `__ip6_rt_update_pmtu()` does not check `dst_metric_locked` and
**rejects** `mtu < 1280` (`net/ipv6/route.c:2847-2872`), which explains the silent 1280-corner
failure in the 6.8 run.

The UDP error path (`net/ipv6/udp.c:494`, `__udp6_lib_err()`) can update a matching socket's PMTU
and queue an error; that is relevant to locally originated traffic, not to a forwarded inner
packet for which the VTEP has no socket. The VXLAN socket is a receive socket for the outer
encapsulation; it is not the inner flow's socket.

### 4.4 Why a forwarded packet can blackhole while a local flow learns

The observed 4.14-shaped sequence is:

1. Inner packet exceeds the actual outer path but is accepted by `ip6_forward()` because the
   inner route still says 1430 (the VXLAN netdev MTU).
2. VXLAN encapsulates it; the outer packet is larger than the transit egress MTU.
3. Transit returns PTB with the transit MTU (e.g. 1450) to the VTEP outer source.
4. The VTEP installs the outer route exception. On a later VXLAN transmit,
   `skb_dst_update_pmtu()` installs the inner route exception (1450 - 70 = 1380).
5. The packet that caused step 3 is already gone. The outer packet cannot be fragmented because
   the forwarded skb is not local; `ip6_fragment()` fails and emits a PTB addressed to the VTEP's
   **outer** source. That PTB is self-addressed (observed on `lo`), not an inner PTB.
6. For a one-shot UDP/ICMP datagram there is no later packet, so the inner sender never learns.
   For TCP, retransmissions supply later packets; once the inner exception exists, a later
   forwarding check can emit the inner PTB (observed as `mtu 1380` on the 6.8 kernel) and the
   connection can recover. Whether 4.14 honors the exception on later forwarded packets is a
   target-qualification question, because its `ip6_dst_mtu_forward()` uses a locked metric or
   egress MTU rather than an unconditional exception lookup.

The target source therefore contains the outer-PMTU learning and the inner route update, but not
the immediate translation of the outer signal to an inner error. The second is the RFC 4459 §3.2
“host behaviour” step.

This is not a claim that all subsequent traffic fails. Losing the first packet is the expected
cost of discovering a smaller PMTU; the deficiency is that the VTEP does not send an inner PTB for
that packet. Later packets can install and honor the inner exception, so a retransmitting transport
can repair the loss. A one-shot datagram cannot, because there is no later packet to trigger the
inner error. The distinction is between a first-packet loss and a persistent failure to inform the
endpoint.

### 4.5 Upstream changes after 4.14

| Commit | Version | Change | Target relevance |
|---|---|---|---|
| `a93bf0ff4490` | 2017 | vxlan: update skb dst PMTU on tx path — adds the unconditional `skb_dst_update_pmtu()` call | Present in 4.14.54 |
| `f15ca723c1eb` | 2018 | net: don't call update_pmtu unconditionally — guard for dst_ops without the callback | Defensive helper shape |
| `6b4f92af3d59` | 2018, v4.20 | geneve/vxlan: don't set exceptions if skb->len < mtu; introduces `skb_tunnel_check_pmtu()` with a plain `skb->len`/encap-MTU check | **Absent in 4.14.54** |
| `4cb47a8644cc` | 2020, v5.9 | tunnels: PMTU discovery support for directly bridged IP packets; adds the GSO-aware length check and ICMP/ICMPv6 replies for bridge ports | **Absent in 4.14.54** |
| `fc68c99577cc` | 2020, v5.9 | vxlan: support PMTU discovery on directly bridged links; calls the helper with `netif_is_any_bridge_port(dev)` | **Absent in 4.14.54** |
| `30a93d2b7d5a` | 2021 | do not modify shared tunnel info when a PMTU reply is built | Later robustness fix |
| `94d166c5318c` | 2023 | correct VXLAN-GPE header length in the PMTU check | GPE only |

Modern `skb_tunnel_check_pmtu()` still updates the inner PMTU rather than building an inner error
when the device is **not** a bridge port. In v6.8 it calls the directly-bridged reply only when
`reply && skb->pkt_type != PACKET_HOST`. The 6.8 routed experiments below reproduce the first-packet
blackhole, so backporting the helper alone would not be a complete routed fix. The bridged reply is
a real feature improvement for bridge ports but is unrelated to a routed overlay.

The target has neither the GSO-aware test nor the bridged reply. It also lacks the later fixes, but
those do not change the fundamental conclusion.

---

## 5. Experimental topology and method

### 5.1 Topology

```
  ep-a --- vtep-a --- transit --- vtep-b --- ep-b
             |  \        |  \        |  /
             |   \_______/   \_______|/
             |      A->B path   B->A path
             vxlan6001 (routed or bridged)
```

Five namespaces (`epa`, `vtepa`, `transit`, `vtepb`, `epb`) and six veth pairs. The underlay is
IPv6 in the primary runs and IPv4 in the comparative control. The overlay is IPv6 in both; the
VXLAN/overlay family is independent of the underlay family.

The topology is deliberately **direction-specific**:

* A→B: `vtepa eth1` → `transit eth0` → `transit eth3` → `vtepb eth2`.
* B→A: `vtepb eth1` → `transit eth2` → `transit eth1` → `vtepa eth2`.

All VTEP underlay interfaces stay at 1500. Only the transit **egress** interface is reduced:

* `transit eth3` is the A→B bottleneck (`PMTUD_AB_MTU`).
* `transit eth1` is the B→A bottleneck (`PMTUD_BA_MTU`).

This satisfies “the bottleneck is on an intermediate routed link, not on the transmitting VTEP
interface”. VTEP loopbacks carry the fixed VTEP endpoint addresses; static /128 routes choose the
direction. The asymmetric design required disabling IPv4 reverse-path filtering in the lab
namespaces; IPv6 has no `rp_filter` knob on this kernel.

Addressing uses documentation space:

| Use | IPv6 | IPv4 control |
|---|---|---|
| VTEP A endpoint | `2001:db8:ff::a/128` (lo) | `203.0.113.100/32` (lo) |
| VTEP B endpoint | `2001:db8:ff::b/128` (lo) | `203.0.113.101/32` (lo) |
| A→B transit links | `2001:db8:aa:1::/64`, `2001:db8:bb:2::/64` | `203.0.113.0/30`, `203.0.113.12/30` |
| B→A transit links | `2001:db8:bb:1::/64`, `2001:db8:aa:2::/64` | `203.0.113.8/30`, `203.0.113.4/30` |
| Access A / B | `2001:db8:1::/64`, `2001:db8:2::/64` | same (access remains IPv6) |
| Overlay | `2001:db8:100::/64` | same |
| Routed probe targets | A: `2001:db8:1::2`, B: `2001:db8:2::2` | same |
| Bridged probe targets | `2001:db8:100::2` and `::3` | same |

The routed overlay puts addresses on the VXLAN interfaces and routes the far access prefix over
the tunnel. The bridged overlay creates a bridge with the access port and the VXLAN port and puts
the endpoints on the shared `2001:db8:100::/64` segment. No production addresses or credentials
are used.

### 5.2 MTU arithmetic used

For an inner IPv6 packet of `I` bytes and a ping payload `P`, `I = P + 48` (40-byte IPv6 header +
8-byte ICMPv6 header + data). The outer packet is `I + 70` over IPv6 and `I + 50` over IPv4.

| Underlay path MTU | Max inner IP over IPv6 | Max ping payload | Max inner IP over IPv4 | Max ping payload |
|---:|---:|---:|---:|---:|
| 1500 | 1430 | 1382 | 1450 | 1402 |
| 1450 | 1380 | 1332 | 1400 | 1352 |
| 1400 | 1330 | 1282 | 1350 | 1302 |
| 1350 | 1280 | 1232 | 1300 | 1252 |
| 1280 | 1210 | 1162 | 1230 | 1182 |

The project defaults are 1430 (IPv6 underlay) and 1450 (IPv4 underlay) for a 1500-byte path. An
explicit `mtu` is authoritative. The harness measures both “one byte below” and “one byte above”
the calculated boundary.

### 5.3 Harness

`test/research/vxlan-pmtud.sh` is a standalone research harness, not a qualification suite. The
repository runner `test/run.sh` syntax-checks it through its recursive `find`, but CI does not
execute it as a suite. It requires root/CAP_NET_ADMIN, iproute2, iputils-ping, iperf3, tcpdump,
ethtool, Python 3, `sysctl`, `iptables`, and `ip6tables`. It creates
only documented-address namespaces and cleans them up on exit. Environment controls include:

```
PMTUD_MODE=routed|bridged
PMTUD_UNDERLAY=v6|v4
PMTUD_AB_MTU / PMTUD_BA_MTU
PMTUD_VXLAN_MTU
PMTUD_ENDPOINT_MTU
PMTUD_PAYLOADS
PMTUD_TESTS=sizes,tcp,udp,change,recovery
PMTUD_OFFLOAD=on|off
PMTUD_SUPPRESS_PTB=0|1
PMTUD_MTU_EXPIRES=<seconds>
PMTUD_UDP_PAYLOAD
PMTUD_CAPTURE / PMTUD_CAPTURE_PACKETS / PMTUD_CAPTURE_SECONDS
PMTUD_REVERSE
PMTUD_CHANGE_MTU
PMTUD_RECOVERY_LOW / PMTUD_RECOVERY_HIGH
PMTUD_TCP_SECONDS
PMTUD_SUFFIX / PMTUD_KEEP
PMTUD_EVIDENCE_DIR
```

A representative run:

```bash
sudo -E env \
  PMTUD_MODE=routed PMTUD_UNDERLAY=v6 \
  PMTUD_AB_MTU=1450 PMTUD_BA_MTU=1500 \
  PMTUD_VXLAN_MTU=1430 PMTUD_ENDPOINT_MTU=1500 \
  PMTUD_TESTS=sizes,tcp PMTUD_PAYLOADS=1332,1333,1382,1383 \
  PMTUD_CAPTURE=1 PMTUD_CAPTURE_PACKETS=60 \
  PMTUD_EVIDENCE_DIR=/tmp/pmtud-run \
  bash test/research/vxlan-pmtud.sh
```

The harness records `run.env`, `topology.txt`, `results.tsv`, route/PMTU snapshots, `/proc/net/snmp6`
counters and bounded pcaps. It warms NDP in both directions before measuring so a cold neighbour
exchange is not mistaken for an MTU failure. The matrix evidence was collected with the harness
defaults of 15 seconds per capture and a 1280-byte snaplen; a long probe sequence can therefore
outlive a late capture, and the outer 1451-byte packets are truncated while their headers and PTB
payloads remain visible. The checked-in harness keeps those bounds and documents them; the
limitation is recorded in §6.8.

### 5.4 Instrumentation

* `ping -6 -M do -s <payload>` for precise inner-packet sizes; both forwarded (ep-a → ep-b) and
  VTEP-local (vtep-a → ep-b) probes; the reverse direction is also probed.
* `iperf3` TCP and UDP; `ss -tin` during TCP for MSS, pmtu, retransmit and cwnd state.
* `ip -6 route get` and `ip -6 route show cache` on the VTEPs for outer and inner PMTU state.
* `/proc/net/snmp6` counters: `Ip6InTooBigErrors`, `Icmp6InPktTooBigs`, `Icmp6OutPktTooBigs`,
  `Ip6FragOKs/Fails/Creates`, `Ip6Reasm*`, `Udp6InErrors`.
* `ip -s link` counters and `ethtool -k/-K` for offload state.
* `tcpdump` on access, overlay and underlay interfaces, with `-s 1280` and packet caps; captures
  are small text/pcap artifacts, not committed binaries. The capture timeout is 15 seconds
  (`PMTUD_CAPTURE_SECONDS`), so a late probe in a long sequence may not be present. Checksum
  offload produces “bad UDP cksum” annotations on the veth path; these are an offload artifact,
  not a dataplane verdict.

---

## 6. Results

### 6.1 Baseline and local MTU enforcement

A 1500-byte underlay, 1430-byte VXLAN MTU, IPv6 overlay:

| Probe | Result |
|---|---|
| 56-byte payload | pass |
| 1382-byte payload (inner 1430) | pass |
| 1383-byte payload | rejected with PTB `mtu=1430` |
| VTEP-local 1383 | local error, `mtu=1430` |

A 1500-byte IPv4 underlay, 1450-byte VXLAN MTU:

| Probe | Result |
|---|---|
| 1402-byte payload (inner 1450) | pass |
| 1403-byte payload | rejected with PTB `mtu=1450` |

Bridged IPv6 on 1500, VXLAN/bridge MTU 1430, endpoint MTU 1430: 1382 passes, 1383 is a local
“message too long, mtu 1430”. This is expected and is **not** the interesting PMTU case; it is the
control that the local MTU is enforced.

### 6.2 Routed IPv6 with a smaller intermediate egress

The matrix used VXLAN MTU 1430, endpoint MTU 1500, and varied the transit egress. `OK` means an
ICMPv6 echo reply was received by a one-shot probe; `FAIL` means no reply. A FAIL at one byte above
the boundary is expected; the point is whether a PTB was delivered.

| Scenario | A→B egress | One-shot A→B payloads | VTEP-local A→B | TCP |
|---|---:|---|---|---|
| m01 | 1450 | 1332 OK; 1333/1382 FAIL; 1383 PTB 1430 (local VXLAN MTU) | 1332 OK; 1333/1382/1383 local error 1380 | completed; pmtu 1380, MSS 1308; 0 retransmits with populated state |
| m02 | 1400 | 1282 OK; 1283/1332 FAIL; 1382 PTB 1330 (later probe) | 1282 OK; 1283/1332/1382 local error 1330 | completed; 51 retransmits |
| m03 | 1350 | 1232 OK; 1233/1282/1382 FAIL | 1232 OK; 1233/1282/1382 local error 1280 | completed |
| m04 | 1280 | 1162 OK; 1163/1232/1233/1382 FAIL | 1162 OK; 1163/1232/1233/1382 FAIL silently | **0 bytes; 14 retransmits** |

At m01 the outer route was `mtu 1450` and the inner route `mtu 1380` after the probes. VTEP A
showed `Ip6FragFails` and `Icmp6OutPktTooBigs`; the self-addressed PTB was captured on `lo`. The
1333 probe triggered the outer PTB and failed; 1382 was the first probe to reach the forwarding
check after the exception and also failed; 1383 then hit the local VXLAN MTU and received PTB
1430, a different mechanism. In m02 the sequence is clearer: 1283 triggered the exception, 1332
(first after) failed, and 1382 (second after) received PTB 1330. This is the one-packet lag
described in §4.4, not a contradiction between rows. When the inner route exception existed, a later TCP
flow’s `ss` showed `pmtu:1380` and `mss:1308`; TCP completed. An earlier 1450 run with a less
populated flow showed 649 retransmits, showing that recovery cost depends on flow state and
retransmission timing.

The 1280 case is the corner case, not just “a smaller number”:

* 1162-byte payload → inner IPv6 1210 → outer 1280: passes.
* 1163-byte payload → inner 1211 → outer 1281: fails, including from the VTEP-local source.
* `ip -6 route get` showed the outer route at 1280 and no inner exception. The 6.8 kernel rejects
  below-1280 PMTU updates (`net/ipv6/route.c:2866-2872`), while the 4.14 source would clamp a
  1210 candidate to 1280. In the 6.8 run the local source therefore does not get a local
  “message too long” error for 1211–1280-byte inner packets: it sends them, the outer packet is
  >1280, and they blackhole. On 4.14 the clamp could instead produce a local error at 1280; that
  is a physical-qualification item.
* TCP sent 0 bytes and recorded 14 retransmits.

There is no way to configure an IPv6 VXLAN MTU of 1210 as a valid IPv6 link. For a full 1280-byte
inner IPv6 packet the underlay must be at least 1350 bytes.

### 6.3 Correct static sizing versus an undersized path

| Scenario | Configuration | Result |
|---|---|---|
| m05 | 1450 path, VXLAN 1380, endpoint 1380 | 1332 passes; 1333/1382 local error `mtu 1380`; no underlay PTB; TCP 7.2 Gbps |
| m06 | 1450 path, VXLAN 1430, PTB suppressed on transit | 1332 passes; 1382 fails; TCP 0 bytes, 13 retransmits |
| m07 | 1450 path, bridged, VXLAN/bridge 1430, endpoint 1430 | 1310/1332 pass; 1382 one-shot fails; VTEP A synthesises inner PTB 1380; TCP 5.8 Gbps |
| m08 | as m07, PTB suppressed | 1332 passes; 1382 fails; TCP 0 bytes, 3 retransmits |

m05 is the operational control: choosing the overlay MTU for the path avoids the underlay PMTU
problem entirely. m06/m08 are the negative controls: suppressing PTB produces a blackhole and no
inner learning. The current project documentation's “size the VXLAN MTU for the underlay” rule is
therefore correct; the research result is that the dynamic path is not a substitute for it on this
kernel.

### 6.4 Bridged behavior and the modern comparison

On 6.8, the directly-bridged path is materially better than the routed path for later packets:

* The transit still sends the outer PTB 1450 to VTEP A.
* VTEP A installs the outer route exception 1450.
* On a subsequent bridged transmit, `skb_tunnel_check_pmtu(..., reply=netif_is_any_bridge_port)`
  builds an inner ICMPv6 PTB with the **inner destination as the source** and `mtu 1380`; this is
  captured at ep-a as `2001:db8:100::3 > 2001:db8:100::2: packet too big, mtu 1380`.
* The first 1382-byte one-shot probe is still lost; the local 1382 probe, run after the outer
  route was learned, receives the PTB. TCP completes.

The target 4.14 has no equivalent. It only calls `skb_dst_update_pmtu()` when `skb_dst(skb)` is
present; a bridged frame has no inner IP dst. It also has no direct reply helper. Outer
fragmentation of the forwarded frame is refused. The practical target behavior is a blackhole for
oversized bridged frames unless the bridge/VXLAN MTU is sized for the underlay. This is a missing
upstream feature, not a project userspace defect; it is nevertheless an important deployment
constraint.

### 6.5 IPv4 underlay: fragmentation instead of PMTUD

With an IPv4 underlay and VXLAN MTU 1450:

* A 1402-byte payload (inner IPv6 1450, outer IPv4 packet 1500) passed at a 1450-byte transit
  egress.
* Capture at the transit egress showed IPv4 fragments: `length 1444, offset 0, flags [+]` and
  `length 76, offset 1424, flags [none]`, same IP ID. The second fragment is the tail of the
  VXLAN packet. The transit router performed the fragmentation; the outer DF bit was clear.
* 1403 (inner 1451) was rejected locally at the VXLAN MTU 1450.
* A 1400-byte egress still delivered 1402-byte payloads by fragmenting the outer packet further;
  TCP completed with 12 retransmits.
* The fixed-remote VXLAN path does not set DF, so this is the expected IPv4 behavior. RFC 7348
  permits intermediate-router fragmentation, but it incurs fragment overhead, loses the
  “no fragmentation” property, and is not PMTUD. If the VTEP's own underlay MTU were reduced, the
  VTEP itself would fragment, which RFC 7348 says it must not do; the project does not expose a
  DF policy. This is not an interoperability guarantee: DF=1, fragment-filtering middleboxes,
  reassembly limits, and still-smaller paths can break it. It is a fallback, not successful PMTUD.

### 6.6 PTB suppression, recovery and path changes

* **Suppression.** Dropping ICMPv6 type 2 in the transit OUTPUT/FORWARD chains produced the same
  one-shot blackhole and 0-byte TCP results, with no PTB counters. The method can distinguish valid
  PTB delivery from a conventional PMTUD black hole.
* **Increase.** With `net.ipv6.route.mtu_expires=10` on the VTEPs, a reduced path failed, an
  immediate increase still failed, and a probe after the timer expired succeeded. The route then
  had no `mtu` exception. This is RFC 8201-consistent: an increase is not learned from a PTB and
  is only probed/expired infrequently; the default is 600 seconds.
* **Change during a flow.** Starting at 1500 and reducing the transit egress to 1450 during an
  established TCP flow produced 115 retransmits; the connection completed (9.7 GB, 6.5 Gbps in
  that run). The route state settled at outer 1450 / inner 1380.
* **Asymmetry.** A 1450/1400 bidirectional setup passed only 1282-byte probes in both directions.
  The reverse ping is not a clean measurement of the B→A path: the echo reply traverses the A→B
  path and is subject to its 1450-byte limit. A one-way UDP/TCP measurement is required for a
  clean asymmetric result; this remains an experimental limitation, not a conclusion about the
  B→A code path.

### 6.7 UDP and TCP traffic

* **UDP 1332 at 1450** (inner 1380, outer 1450): 939 datagrams, 0 lost; the path is exactly
  full-sized and works.
* **UDP 1382 at 1450** (inner 1430, outer 1500): the sender reported only 3 datagrams and the
  receiver 0. The application/socket stopped after the MTU error. This is consistent with the
  one-shot blackhole and with an application that does not implement its own PMTUD; it is not a
  bulk-loss percentage from a completed UDP stream.
* **TCP**: with a populated inner PMTU (`ss`: `pmtu:1380`, `mss:1308`) the connection completed at
  high throughput with 0 retransmits in m01. In a less populated run the same path cost 649
  retransmits before recovery. TCP's retransmissions are the recovery mechanism; a UDP or
  one-shot application does not get it for free. TCP completion is **not** evidence that PMTUD is
  correct for all traffic; it shows only that a retransmitting transport can repair the first
  loss.
* **Offload**: disabling veth GSO/GRO/TSO did not change the one-shot pattern; TCP still
  completed but at lower throughput (1.19 Gbps in m11 vs multi-Gbps in m01, not a controlled
  throughput comparison). Capture text shows checksum-offload artifacts; treat the “bad UDP
  checksum” annotation as a capture artifact, not a drop.

### 6.8 What the matrix does not establish

* No physical ER-X or 4.14 runtime was executed. The 4.14 statements are source analysis; the
  runtime statements are 6.8 namespace evidence.
* The exact 4.14 behavior for later packets/TCP recovery is not measured. The source has the same
  outer-refusal structure but a different MTU lookup helper; hardware qualification is required.
* Reverse-direction ping results are confounded by the reply path.
* A second destination/VTEP was not introduced; per-destination PMTU scoping remains unexercised.
* The exact effect of GSO/GRO on the first packet of a TCP flow was not isolated; the offload-off
  run is a sensitivity check, not a controlled matrix.
* The capture evidence used a 15-second per-capture timeout and a 1280-byte snaplen; late probes
  can be absent, and 1451-byte outer packets are truncated (headers and PTB payloads remain
  visible).

---

## 7. Packet evidence

The full pcaps and text dumps are in the session evidence directories:
`matrix-m01` … `matrix-m14` (the original m13 no-op change run is superseded by
`pmtud-change-1450-02`), `pmtud-v6-routed-1450-pcap-02`,
`pmtud-v6-routed-1450-asym-01`, `pmtud-bridged-1450-capture-01`,
`pmtud-v4-routed-1450-capture-01`, `pmtud-v6-routed-1450-udp1332`,
`pmtud-v6-routed-1450-udp1382`. Selected excerpts are committed under
[`evidence/`](evidence/); the change summary is in
[`evidence/change-1450.txt`](evidence/change-1450.txt). The binaries are intentionally not
committed.

Representative excerpts:

**Outer PTB from the transit router (1450 egress), captured at VTEP A `eth2`:**

```text
2001:db8:aa:1::1 > 2001:db8:ff::a: ICMP6, packet too big, mtu 1450
```

**Self-addressed PTB from the VTEP's failed outer fragmentation, captured on VTEP A `lo`:**

```text
2001:db8:ff::a > 2001:db8:ff::a: ICMP6, packet too big, mtu 1450
```

This is the key packet: it is not sent to `2001:db8:1::2` (the inner sender). The endpoint capture
for the same one-shot probes shows only the echo requests, no PTB.

**Outer VXLAN packet at VTEP A `eth1` (1500-byte interface; the transit 1450 egress is later):**

```text
IP6 (hlim 64, next-header UDP (17) payload length: 1411)
  2001:db8:ff::a.54591 > 2001:db8:ff::b.4789: VXLAN, vni 6001
  inner: 2001:db8:1::2 > 2001:db8:2::2: ICMP6, echo request
```

**Inner PTB observed after an inner route exception existed (1450 TCP run):**

```text
2001:db8:1::1 > 2001:db8:1::2: ICMP6, packet too big, mtu 1380
```

**Bridged direct PTB on 6.8 (source is the inner destination, as the helper swaps inner S/D):**

```text
2001:db8:100::3 > 2001:db8:100::2: ICMP6, packet too big, mtu 1380
```

**IPv4 transit fragmentation (same IP ID, offsets 0 and 1424):**

```text
IP (tos 0x0, ttl 63, id 47183, offset 0, flags [+], proto UDP (17), length 1444)
   203.0.113.100.54591 > 203.0.113.101.4789: VXLAN, vni 6001
IP (tos 0x0, ttl 63, id 47183, offset 1424, flags [none], proto UDP (17), length 76)
   203.0.113.100 > 203.0.113.101: ip-proto-17
```

**Route state on VTEP A after the 1450 probes:**

```text
2001:db8:ff::b ... mtu 1450        (outer route exception)
2001:db8:2::2  ... mtu 1380        (inner route exception)
```

---

## 8. Disposition of each observation

| ID | Observation | Classification | Disposition |
|---|---|---|---|
| O1 | Local VXLAN MTU enforcement is correct: 1430/1450 boundaries and explicit MTU work | Standards-permitted behavior; project userspace correct | No change |
| O2 | Routed IPv6: first oversized inner packet is dropped without an inner PTB; one-shot UDP/ICMP blackhole; TCP may recover after retransmission | **Upstream Linux limitation** (present in unmodified 4.14.54; also observed on 6.8 routed); RFC 4443 §3.2 / RFC 4459 §3.2 gap | Do not patch speculatively; document. Physical confirmation of later-packet 4.14 behavior is required |
| O3 | Target 4.14 has no directly-bridged PTB; bridged oversize frames blackhole | **Upstream Linux 4.14 missing feature** (v4.20/v5.9 additions); not a project module defect | Document static sizing; a backport needs separate authorization |
| O4 | 1280-byte IPv6 underlay leaves 1210; 1211–1280-byte inner packets blackhole; 4.14 clamps below 1280, 6.8 rejects it | **Configuration/protocol limitation** (RFC 8200/8201) | Existing docs already state the 1210/1350 rule; no new doc item. Physical 4.14 check of clamp-vs-reject remains |
| O5 | IPv4 underlay works by intermediate fragmentation (DF=0) | **Upstream Linux behavior / standards-permitted** (RFC 7348 intermediate-router fragmentation); not PMTUD | Document trade-off; avoid VTEP-originated fragmentation |
| O6 | PMTU increase requires the route-exception timer; immediate increase still fails | Standards-permitted (RFC 8201/1191) | Document; operational planning, not a code change |
| O7 | One-shot ICMP/UDP failure vs TCP recovery at the same path | Upstream behavior; application/protocol dependency | Document the loss of at least one datagram on a PMTU decrease; recommend PLPMTUD/known sizing for UDP |
| O8 | Oversized iperf3 UDP sent 3 datagrams and stopped; 0 received | Experimental/application behavior; consistent with O2 | Retain as a limitation; use a one-way UDP counter in any follow-up |
| O9 | Reverse ping results are confounded by the reply path | Experimental artifact | Use one-way traffic; deferred |
| O10 | No physical ER-X/4.14 runtime; source lineage is strong but not a hardware test | Unresolved: physical qualification | Execute the procedure in §10 on a lab ER-X |
| O11 | Documentation does not state the routed one-packet/no-inner-PTB behavior (O2) or the 4.14 bridged no-reply behavior (O3) explicitly | **Project documentation gap** | Proposed text in §9.2 items 1-2; separate maintainer review |

No **project userspace defect** and no **project kernel-module defect** was found. The vendor
deltas do not change the VXLAN PMTU logic, but they touch `net/ipv6/ip6_output.c`/`route.c` and the
forward-MTU helper, so they are not proof that the target stack behaves exactly like upstream. The
module source is upstream 4.14.54. The correct engineering response is to make the deployment
constraint visible, not to change the product under a research assignment.

---

## 9. Recommendations

### 9.1 Do not change product code in this task

The evidence does not justify a userspace change, a version change, or a kernel-module edit under
ENG-IPV6-09. The project's documented “size the VXLAN MTU for the underlay” rule is the correct
operational answer on 4.14. A commit-time check cannot know an intermediate path MTU.

### 9.2 Proposed documentation additions (for separate maintainer approval)

The canonical places are `docs/architecture.md` §6, `docs/deployment.md` §8.1 and the support
matrix. Proposed wording, to be reviewed before applying:

1. **Routed PMTU.** “On the supported 4.14.54-UBNT kernel, a routed VXLAN does not translate an
   outer ICMPv6 Packet Too Big into an inner Packet Too Big for the packet that discovers the lower
   PMTU. The first oversized inner packet is dropped and the VTEP's outer-fragmentation failure
   produces a PTB addressed to the VTEP itself. A one-shot UDP or ICMP datagram can therefore be
   lost; TCP requires retransmission to recover. Size the VXLAN MTU statically for the worst-case
   underlay path; do not rely on dynamic PMTUD as the primary design.”
2. **Bridged PMTU.** “The 4.14 kernel has no directly-bridged ICMP/ICMPv6 reply. A bridged VXLAN
   must be sized for the underlay; oversized frames can be silently dropped. Modern Linux behaves
   differently; do not infer modern behavior from the supported platform.”
3. **IPv4 underlay.** “With an IPv4 underlay the fixed-remote VXLAN uses DF=0; intermediate routers
   may fragment encapsulated packets. This is permitted by RFC 7348 but is not PMTUD and should not
   be presented as a no-fragmentation design.”
4. **Operational diagnostics.** “Do not infer PMTU failure from ping latency or a single lost
   packet. Inspect the outer and inner route exceptions, `Ip6FragFails`, `Icmp6OutPktTooBigs` and
   packet captures; distinguish a local VXLAN MTU PTB from an underlay PTB.”

These are documentation changes, not authorization for kernel work.

### 9.3 Optional engineering follow-up (requires explicit authorization)

* Add a lab hardware run to determine whether 4.14 later-packet forwarding honors the inner route
  exception and whether TCP recovers; the 6.8 result must not be assumed.
* If a future fix is desired, investigate a targeted outer-PTB-to-inner-PTB translation in the
  VXLAN/UDP tunnel path, or a controlled `skb_tunnel_check_pmtu`-style backport. A bare helper
  backport does not address the routed first-packet loss observed on 6.8. Do not deploy a
  speculative MIPS kernel change.
* For UDP-heavy deployments, document PLPMTUD (RFC 8899) or application-level sizing; do not use
  blanket TCP MSS clamping as a substitute for either PMTUD or path sizing.

### 9.4 No scope expansion

Do not add EVPN, dynamic peers, a new qualification framework, a CI architectural change or a
public IPv6 mirror as part of this work. The harness is a research tool, not a supported product
interface.

---

## 10. Proposed physical ER-X qualification procedure

This procedure is **not executed** in this task. It must use a lab ER-X or a second device; the
maintainer's production ER-X is off limits. Do not reboot, install packages, change live
configuration, or use production credentials on the production router.

### 10.1 Preconditions

* Lab ER-X with the supported EdgeOS 3.0.1 / Linux 4.14.54-UBNT build and the project package.
* A second VTEP (lab ER-X or Linux peer) and one intermediate router that can set an egress MTU.
* Console/management path independent of the VXLAN underlay.
* `tcpdump` on the ER-X (vendor version is old; record it), `iperf3` or an equivalent traffic
  generator, and a way to capture on the peer.
* Record `sha256sum` of `vxlan.ko`, `modinfo vxlan`, `vermagic`, EdgeOS build and kernel version.
* Use documentation addresses only; do not commit live addresses.

### 10.2 Topology and baseline

`ep-a — VTEP-A (ER-X) — transit — VTEP-B (lab) — ep-b`, IPv6 underlay and IPv6 overlay first.
Keep every VTEP underlay interface at 1500; put the constraint on the transit egress. Baseline:
VXLAN MTU 1430, ping 1382 passes, 1383 is rejected with PTB `mtu=1430`.

### 10.3 Measurements

1. **1450 egress.** Set the transit A→B egress to 1450. Flush PMTU state if the lab permits it.
   Send one-shot `ping -6 -M do -s 1333` and `-s 1382`, then repeat each three times. Capture at
   the ER-X underlay, the transit both sides, the peer underlay and the endpoint. Record outer and
   inner `ip -6 route get`, `/proc/net/snmp6` and `dmesg`.
   Expected from source/6.8: outer PTB 1450; ER-X self-addressed PTB; first one-shot packets lost;
   later packets may produce an inner PTB 1380. Record the exact target behavior rather than
   assuming it.
2. **1400, 1350, 1280.** Repeat with the boundaries 1282, 1232 and 1162. At 1280, verify whether
   the target sends a local error or silently drops 1163–1232; capture on the endpoint.
3. **TCP.** Run `iperf3 -c` for 10–20 seconds; record `ss -tin` (pmtu/MSS/retransmits) and the
   server result. Repeat with the transit MTU reduced during the flow. Verify whether the target
   recovers and at what cost.
4. **Bridged.** Repeat the 1450 case with a bridge and VXLAN port; endpoint MTU 1430, then 1500
   as a misconfiguration control. The target is expected to lack a direct PTB; do not report a
   modern-Linux result as hardware evidence.
5. **IPv4 underlay.** Repeat the 1450 case with IPv4 outer and VXLAN MTU 1450. Capture on the
   transit egress; verify DF=0 and fragment IDs/offsets. Do not configure the VTEP egress below
   1500 unless testing VTEP-originated fragmentation.
6. **PTB suppression.** Drop ICMPv6 type 2 in the transit OUTPUT/FORWARD chain; verify the
   resulting blackhole and absence of route-exception learning; restore.
7. **Recovery.** If the sysctl is writable, set `net.ipv6.route.mtu_expires` to 10 seconds in the
   lab namespace; reduce, restore and verify recovery after expiry. Otherwise wait the default
   600 seconds or use a fresh flow and record the limitation.
8. **UDP.** Use a one-way sender/receiver with exact payload sizes 1332 and 1382; count received
   datagrams rather than relying only on `iperf3`'s sender summary.

### 10.4 Evidence and safety

Record the topology, exact commands, module hashes, captures and raw counters; label the result
**H** only for the ER-X dataplane. A namespace result is **N**, source analysis **I/L**. Do not
weaken a requirement because hardware is unavailable. If a test cannot be executed, record it as
skipped/unsupported, not passed.

---

## 11. Unresolved questions

1. Does 4.14 `ip6_forward()` honor the inner route exception on later forwarded packets, or does
   its `ip6_dst_mtu_forward()`/locked-metric logic suppress the inner PTB that 6.8 emits? This
   determines whether TCP can recover on the target at all.
2. What is the exact first-packet/GSO behavior on the MIPS dataplane? The 6.8 offload-off run is a
   sensitivity check, not a target measurement.
3. Does the target's bridged path ever generate an inner PTB, or is it always a blackhole? Source
   says no helper; physical confirmation is still required.
4. How is learned PMTU scoped across a second VTEP/destination? The route exception is per outer
   destination and per inner flow; this was not tested.
5. Is a one-way asymmetric path measurement materially different from the reply-confounded ping
   result? A one-way UDP/TCP run is needed.
6. Does the packaging/verification pipeline ever rebuild `vxlan.ko`, or is the vendored binary the
   only target artifact? The source-level lineage is strong; a reproducible target build would
   strengthen the claim but is outside this research task.

---

## 12. Reproduction and repository state

* Base commit: `c2c557a1b17bb71d17f18ce762f0d7b692b25997`.
* Branch: `research/vxlan-pmtud`.
* Baseline `bash test/run.sh`: 376 checks, all passing.
* Research harness: `test/research/vxlan-pmtud.sh`; manual `shellcheck -S warning` clean, but not
executed by CI (only `bash -n` through `test/run.sh`).
* No product userspace, template, installer, package, kernel-module, CI or release file was
  changed.
* `crane.txt` is preserved untracked.
* The report and harness are committed on the research branch; the commit hash is reported in the
  task response. The branch is not pushed or merged.
* Evidence directories are session scratch, not committed. Selected text excerpts are in
  [`evidence/`](evidence/); no large pcap or binary artifact is committed.

The target (4.14) claims in this report are source-level unless explicitly marked as 6.8 namespace
observations. They must not be read as physical ER-X qualification.

---

## 13. References

Standards:

* RFC 7348, *Virtual eXtensible Local Area Network (VXLAN)*, §4.3.
* RFC 8200, *Internet Protocol, Version 6 (IPv6) Specification*, §4.5 and §5.
* RFC 8201, *Path MTU Discovery for IP version 6*, §3–§4.
* RFC 4443, *Internet Control Message Protocol (ICMPv6) for the Internet Protocol Version 6
  (IPv6) Specification*, §2.4 and §3.2.
* RFC 1191, *Path MTU Discovery*, §2, §4 and §6.
* RFC 4459, *MTU and Fragmentation Issues with In-the-Network Tunneling*, §3.1–§3.2.
* RFC 8899, *Packetization Layer Path MTU Discovery for Datagram Transports*.
* RFC 8900, *IP Fragmentation Considered Fragile*, BCP 230.

Source and history:

* Vendor GPL kernel `kernel_5753457-g001c7c22e530.tgz`, Linux 4.14.54-UBNT;
  `drivers/net/vxlan.c` SHA-256 `161c0e84…` identical to upstream stable v4.14.54.
* Upstream stable v4.14.54 and contemporary v6.8/v6.12 source for `drivers/net/vxlan.c` /
  `drivers/net/vxlan/vxlan_core.c`, `net/ipv6/ip6_udp_tunnel.c`, `net/ipv6/ip6_output.c`,
  `net/ipv6/icmp.c`, `net/ipv6/route.c`, `net/ipv6/udp.c`, `net/ipv4/ip_tunnel_core.c`,
  `net/ipv4/ip_output.c`, `net/ipv4/icmp.c`.
* `a93bf0ff4490` (vxlan: update skb dst pmtu on tx path).
* `6b4f92af3d59` (geneve, vxlan: don't set exceptions if skb->len < mtu; introduces the
  `skb_tunnel_check_pmtu()` helper with a plain length check).
* `4cb47a8644cc` and `fc68c99577cc` (GSO-aware check and directly-bridged PMTU support).
* `30a93d2b7d5a` (shared tunnel-info fix).
* Repository: `docs/architecture.md`, `docs/deployment.md` §8.1,
  `docs/address-family-support-matrix.md`, `docs/kernel-provenance.md`,
  `docs/engineering-backlog.md`, `test/ipv6-only-netns.sh`.
