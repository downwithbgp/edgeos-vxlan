# FRRouting MIPS stabilization and stable physical IPv6 EVPN

**Status:** Phase VI complete, 2026-11-29. The primary MGMTd stabilization
milestone and the physical multipoint/scaling work are recorded; the MAC
Mobility extended-community origination sub-result was not observed and is
explicitly not claimed.
**Base:** `9d4d8839b69f96534791939b764ccb316778f895` (PR #17 merge, `origin/main`).
**Branch:** `research/frr-mips-stabilization`.
**Target:** EdgeRouter X (`ER-e50`), EdgeOS 3.0.1 build 5862409, Linux
`4.14.54-UBNT`, MIPS 1004Kc, 253,192 kB RAM, 220,080 kB NAND.
**FRR:** 10.7.1, pinned commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`,
plus the two portability patches in `test/research/frr-mips-align/patches/`.
**Reference:** two separate dev-host containers running native FRR 10.7.1
(`evpn-frr-lab:10.7.1`) and GoBGP 3.37.0 for the off-device control-plane
check.
**Evidence classes:** **I** source, **A** automated off-device, **N** Linux
namespace, **N6** isolated IPv6 namespace, **H** physical ER-X hardware.
**Qualification level:** A (IPv6 dataplane over dual-stack infrastructure,
with IPv4 management connectivity). This is not Level C or D.

## 1. Result

The FRR management-message alignment defect is resolved and physically
qualified:

* `mgmt_msg_send_msg()` appended `struct mgmt_msg_hdr` directly into a shared
  output stream at an arbitrary `endp`. A payload length not divisible by 4
  left the next header misaligned; the typed `mhdr->len` store compiled to
  `sw s6,4(v0)` and raised SIGBUS on strict-alignment MIPS.
* A minimal, portable correction builds the header in a naturally aligned
  local object and `memcpy()`s it into the stream. The serialized bytes are
  unchanged. On MIPS the copy lowers to `swl`/`swr`, not a plain word store.
* The correction is retained as two upstream-format patches against the
  pinned FRR source, with a regression test. The unpatched code fails the
  test on strict-alignment MIPS (SIGBUS) and under UBSan alignment checking;
  the patched code passes both and preserves byte-exact framing and stream
  rotation.
* A coherent `--enable-mgmtd` MIPS build (mgmtd, zebra, bgpd, staticd, vtysh,
  libfrr, libmgmt_be_nb) from the same source and dependency closure was
  qualified off-device and then deployed privately to the physical ER-X.
* On the ER-X, mgmtd starts, zebra registers as backend client 1, the
  northbound `NB_OP_CHANGE`/`BE-client` loop is gone, and there is no
  alignment-induced SIGBUS. A real IPv6 BGP EVPN session is established with
  a separate Linux VTEP; zebra programs the vendor-kernel bridge/VXLAN FDB and
  tenant IPv6 traffic crosses VNI 5001.
* Physical stability, multipoint, mobility and route-scaling results are
  recorded in the sections below.

Not claimed: a production package, persistent FRR installation, EdgeOS
daemon replacement, IPv6-only management (Level C), IPv6-only dependency
acquisition (Level D), saturation throughput, or unlimited operational
stability. The target remains a single ER-X research platform.

## 2. Scope and safety

The maintainer authorized physical access to the ER-X, temporary private
staging, dedicated network namespaces, owned experimental interfaces,
bounded daemon operation and exact cleanup. The experiment did not:

* change production routing, policy routing, firewall, physical interface
  ownership or the existing Route64 VXLAN;
* install a package, replace a system library/loader, replace an EdgeOS
  daemon, install a startup service or alter a configuration template;
* reboot, factory-reset, unload a kernel module, or patch the vendor kernel;
* use production configuration or credentials as test fixtures;
* perform saturation traffic.

Production state was backed up and verified before the experiment. The
experimental path is a macvlan on the host-facing production LAN VLAN moved
into a dedicated namespace; the default namespace never receives an
experimental address, route or firewall exception. All experiment addresses
are new `::5e11`/`::5e12`/`::5e13` suffixes on the production `/64`; tenant
addresses are `2001:db8:60::/64`. The production `/64`, interface names,
serial, MACs and BGP peer addresses are withheld from this record.

## 3. Hardware and repository baseline (H0)

| Item | Value |
|---|---|
| Platform | EdgeRouter X, `ER-e50`; MIPS 1004Kc |
| Firmware | EdgeOS 3.0.1, build 5862409 |
| Kernel | Linux `4.14.54-UBNT`, 4 CPUs |
| RAM | 253,192 kB total; 101,012 kB `MemAvailable`; no swap |
| NAND / `/tmp` | 127,616 kB free / 126,572 kB free |
| Load | 1.93 / 1.53 / 1.48 |
| Production config | `/config/config.boot`, 51,840 bytes, SHA-256 `92aaf640…c174cd` |
| Production BGP | 2 neighbors, 1 Established |
| Routes | 11 IPv4, 18 IPv6 (2 BGP, 2 FIB) |
| Firewall | 157 IPv4 + 141 IPv6 rules, 35 ipsets |
| Namespaces / experiment | none |
| Kernel errors | 0 OOM/call-trace/alignment/watchdog lines |
| cgroup memory controller | absent; `/sys/fs/cgroup` is a read-only tmpfs |

The full sanitized baseline is in
[`evidence/frr-mips-stabilization/physical/baseline-summary.md`](evidence/frr-mips-stabilization/physical/baseline-summary.md).

The repository baseline was verified at `9d4d883`; the off-device suite was
green at 376 checks before and after the branch changes. `crane.txt` and
unrelated `sadr-*` work were preserved.

## 4. Upstream investigation

The pinned 10.7.1 tree already contains the **receive-side** alignment fix
`ae7d79f8ff25` (PR #21651, fixing #20087), which keeps one message per stream
so receive headers start at offset 0. Commit
`5959a3d0cbc73b0c41134bf0d9944a6bd40ba510` is a stable backport of that fix,
not a send-side change.

The **send-side** typed store remains in upstream `master` and `stable/10.7`
as of 2026-11-29:

```c
mhdr = (struct mgmt_msg_hdr *)(STREAM_DATA(s) + s->endp);
mhdr->marker = MGMT_MSG_MARKER(version);
mhdr->len = mlen;
```

No upstream issue or pull request addressing this send-side store was found.
The contribution is therefore new work, not a duplicate. Details and URLs:
[`evidence/frr-mips-stabilization/upstream/upstream-status.md`](evidence/frr-mips-stabilization/upstream/upstream-status.md).

## 5. Root cause and minimal reproduction

`struct mgmt_msg_hdr` is two `uint32_t` fields (`marker` at 0, `len` at 4),
size 8, alignment 4. Messages are appended without padding, so after a
1-byte payload the next header starts at stream offset 9. The real
`mgmt_msg_send_msg()` fault was captured with gdb:

```text
Thread 1 received signal SIGBUS
mgmt_msg_send_msg (...) at lib/mgmt_msg.c:330
330     mhdr->len = mlen;
=> 0x2b3909d4 <mgmt_msg_send_msg+216>:  sw s6,4(v0)
   v0 = 0x55572069, s6 = 0x0000000c
```

The fault address is `v0 + 4 = 0x5557206d`; required alignment 4, actual
mod 4 = 1. The stream buffer base was 4/8-aligned (`0x55572060`); the
misalignment comes from `endp = 9`, not from the allocator.

The minimal probe `test/research/frr-mips-align/mgmt_align_probe.c` calls the
real `libfrr` function with a 1-byte message and then a 4-byte message. It
prints:

```text
sizeof(mgmt_msg_hdr)=8 align=4 marker=0 len=4
sizeof(mgmt_msg_header)=24 align=8 refer_id=8 req_id=16
after msg1: base=0x55572060 endp=9 endp_mod4=1 next_hdr=0x55572069
```

Unpatched MIPS `libfrr`: SIGBUS, exit 135. Patched `libfrr`: exit 0 and
bytes `012323230900000041012323230c00000042434445`.

## 6. Correction and audit

The correction is in patch 0001:

```c
{
    struct mgmt_msg_hdr hdr = {
        .marker = MGMT_MSG_MARKER(version),
        .len = mlen,
    };

    /*
     * The append point is not guaranteed 4-byte aligned after a
     * payload of non-multiple-of-4 length.
     */
    memcpy(STREAM_DATA(s) + s->endp, &hdr, sizeof(hdr));
}
stream_forward_endp(s, sizeof(struct mgmt_msg_hdr));
```

Requirements preserved: header framing, field layout and host byte order,
marker/version and length semantics, stream offsets and queue behavior,
protocol compatibility, no uninitialized padding. There is no architecture
special-casing, structure packing, disabled check, signal suppression or
compiler option change.

Audit: the only typed write into an arbitrary stream offset is the send-side
header. `mgmt_msg_read()` and `mgmt_msg_procbufs()` access the header at
offset 0 of a freshly allocated (max-aligned) stream; the receive-side fix
guarantees one message per stream. Native message payloads start at header
offset 8 and remain aligned.

The patched MIPS disassembly uses `swl`/`swr` for the header write; there is
no plain `sw` to the stream destination. The 8-byte copy cannot be optimized
back to an unaligned word store because the destination alignment is unknown.

## 7. Regression test

Patch 0002 adds `tests/lib/test_mgmt_msg.c` and the `tests/lib/subdir.am`
registration. It covers:

* naturally aligned first message;
* misaligned append offsets after payload lengths 1, 3, 5, 2, 7 and 4;
* every alignment residue class;
* byte-exact framing against a locally built expected buffer;
* stream rotation when a 56-byte payload exactly fills a 64-byte stream, and
  multiple queued streams;
* `ntxm` accounting.

Results:

| Configuration | Unpatched | Patched |
|---|---|---|
| MIPS32 strict alignment, real `libfrr` | SIGBUS (exit 135) | `mgmt_msg tests passed`, exit 0 |
| x86 UBSan `-fsanitize=undefined -fno-sanitize-recover=alignment` | member access at `mgmt_msg_send_msg` (address mod 4 = 1) | pass |
| Existing `tests/lib/test_stream` on MIPS | not affected | exit 0 |

Evidence: [`evidence/frr-mips-stabilization/alignment/`](evidence/frr-mips-stabilization/alignment/).

## 8. Coherent MGMTd MIPS build

A clean tree was produced from the pinned commit plus both patches and built
with the established Debian 9 mipsel crossenv, GCC 6.3.0, target glibc 2.24
sysroot, and the same dependency closure.

| Item | Identity |
|---|---|
| Source | `f8c0b08` + patch commits `d9f798d7f`, `cf43a6285` |
| Configure | `--enable-vtysh --enable-mgmtd`, user/group root, capabilities disabled, unused daemons disabled |
| Compiler | `mipsel-linux-gnu-gcc` 6.3.0, `-march=mips32r2 -mfpxx -O2 -g` |
| ELF | ELF32 LSB MIPS o32, `0x70001007` (`noreorder,pic,cpic,o32,mips32r2`), hard-float FPXX |
| Interpreter | `/lib/ld.so.1` |
| Max GLIBC | 2.19 (target 2.24) |
| Exported libfrr symbols | 2180, identical to the failing mgmtd variant |

The three staged copies are preserved: the accepted `--disable-mgmtd`
baseline, the original `--enable-mgmtd` failing variant, and the corrected
`--enable-mgmtd` build. Binary hashes/build IDs, the configure line and the
footprint are in
[`evidence/frr-mips-stabilization/build/phase4-identities.txt`](evidence/frr-mips-stabilization/build/phase4-identities.txt).

The corrected minimal deployment (with the target library closure) is
20,943,293 bytes / 86 entries / 6,368,017 bytes compressed, versus
19,286,108 bytes for the accepted no-mgmtd minimal payload and 20,181,074
bytes for the failing mgmtd payload. The delta over the accepted baseline is
the mgmtd machinery: `mgmtd` 396,764 B, `staticd` 266,564 B,
`libmgmt_be_nb` 231,792 B, plus the additional target library files and
small code-size differences. This is a minimal research payload, not a full
production installation.

## 9. Off-device runtime qualification

A complete runtime closure was assembled from the corrected install and the
target loader/libc, then exercised under qemu-mipsel in an isolated netns:

| Check | Result |
|---|---|
| MIPS dynamic loading and daemon versions | PASS (`zebra/bgpd/mgmtd/staticd` 10.7.1) |
| mgmtd initialization | PASS |
| zebra backend registration | PASS (`client-id: 1`) |
| vtysh connectivity | PASS |
| Configuration transaction | PASS (`interface lo description` applied and persisted) |
| ZAPI operation | PASS (zebra clients; bgpd interface/VNI state) |
| IPv6 BGP EVPN via GoBGP 3.37.0 | PASS, Established, type 2 MAC/IP + type 3 received (2 prefixes) |
| zebra restart / re-registration | PASS |
| mgmtd restart / re-registration | PASS |
| SIGBUS | 0 |
| `NB_OP_CHANGE` | 0 |
| `BE-client` errors | 1, only the intentional mgmtd TERM disconnect; no retry loop |

The qemu-user VXLAN path is not usable for dataplane qualification: a VXLAN
or bridge plus bgpd triggers `netlink-dp-in recvmsg overrun: Invalid
argument`, which FRR deliberately treats as unrecoverable. Zebra `-s 4194304`
extends the window but does not remove it. This is the known qemu-user
netlink limitation, not the MGMTd alignment defect. Overlay/FDB/dataplane
qualification is therefore reported only from the physical 4.14.54-UBNT
kernel.

Evidence: [`evidence/frr-mips-stabilization/offdevice/`](evidence/frr-mips-stabilization/offdevice/).

## 10. Physical deployment and functional result

The corrected payload was staged at `/root.dev/vxres-20261129b/root` on NAND
(20.1 MB). All 69 files verified against a SHA-256 manifest; native
`zebra`, `bgpd`, `mgmtd`, `staticd` and `vtysh` executed through the target
loader/libc. No package, system library or EdgeOS daemon was replaced.

A dedicated namespace `vxres6` used a macvlan on the host-facing production
LAN VLAN, bridge `bre6`, traditional VXLAN `vxe6` (VNI 5001, `nolearning`),
and tenant endpoint `2001:db8:60::1`. The reference container used an
isolated macvlan, bridge, VXLAN and tenant `2001:db8:60::2`. No remote FDB
entry was installed manually; zebra programmed the EVPN FDB.

Observed on the ER-X after the session established:

* `mgmtd` backend registration: `zebra registers with mgmtd (client-id: 1)`;
* `show zebra`: EVPN On, 4 MB kernel socket buffer;
* `show bgp l2vpn evpn summary`: Established, 3 prefixes received/sent;
* `show evpn vni 5001`: L2 on `vxe6`, bridge `bre6`, one remote VTEP;
* `show evpn mac vni 5001`: local tenant MAC and remote reference MAC;
* `ip -f bridge neigh show dev vxe6`: remote MAC `extern_learn`, all-zero
  flood entry, and the remote VTEP destination;
* tenant ICMPv6 5/5 in each direction (0% loss), around 1 ms.

No SIGBUS, no `NB_OP_CHANGE`, no `BE-client` loop, and no sustained CPU or
log growth were present.

## 11. Stability and resource results

The aggregate budget and watchdog are recorded in
[`evidence/frr-mips-stabilization/physical/resource-budget.txt`](evidence/frr-mips-stabilization/physical/resource-budget.txt).
The target has no cgroup memory controller, so containment is a measured
threshold plus device-local watchdog, not a hard limit.

| Milestone | Result |
|---|---|
| Five-minute functional run | PASS; 11/11 tenant probes, BGP Established, 0 SIGBUS/NB/BE; max PSS 24,314 kB, max RSS 33,680 kB, min `MemAvailable` 85,116 kB, max log 12 kB |
| Thirty-minute run | PASS; 70/70 tenant probes, BGP Established (up 36:31 at collection), 0 SIGBUS/NB/BE; max PSS 24,314 kB, max RSS 33,680 kB, min `MemAvailable` 79,304 kB, min NAND 117,468 kB, max log 12 kB, steady-state CPU 0%; production config SHA-256 unchanged |
| Two-hour run | PASS; 234/234 tenant probes over 2:00:36 continuous uptime, BGP Established, 0 SIGBUS/NB/BE; max PSS 24,314 kB, max RSS 33,680 kB, min `MemAvailable` 79,004 kB, min NAND 117,328 kB, max log 12 kB, steady-state CPU ≤1%; production config SHA-256 unchanged |

The five-minute CPU maximum of 52% is the startup sample; steady-state
samples are 0%. The daemon RSS values (mgmtd ~8.3 MB, zebra ~9.3 MB,
bgpd ~12.9 MB) are the native MIPS process sizes; PSS accounts for shared
libfrr/libyang pages once.

## 12. Multipoint, mobility and route scaling

A second isolated reference container (`PREFIX::5e13`) was added to the
physical fabric. The ER-X learned both IPv6 VTEPs for VNI 5001:

* two BGP EVPN neighbors Established, 3 prefixes each way;
* two remote VTEPs and two all-zero FDB destinations, one per VTEP;
* tenant ICMPv6 3/3 in each direction for both references;
* BUM multicast `ff02::1` captured as one VXLAN copy at each reference
  (42 packets each), with the matching inner ICMPv6 request;
* unknown-unicast ARP and broadcast UDP inner frames captured on both
  references; IPv4 known unicast 3/3 to both;
* TCP `HTTP/1.0 200 OK` and UDP `hello-udp` over the multipoint VNI.

No remote FDB entry was manually installed. The MAC/IP association used the
identified local diagnostic SVI/static-neighbor input.

**Individual VTEP withdrawal.** Stopping reference B removed its EVPN routes
and VTEP: the ER-X kept one remote VTEP (`::5e12`), one all-zero destination,
A forwarding 3/3, and B forwarding 0/2 (100% loss). Restarting B restored
both neighbors, both VTEPs and B forwarding 3/3.

**MAC mobility.** A dedicated `02:00:00:00:60:99` endpoint moved from A to B.
The remote FDB destination changed to B, A's stale route/VTEP state was
removed, and a continuous tenant ping completed 150 packets with 149 replies
and 0% reported loss. A duplicate-detection variant kept both VTEPs
advertising while the endpoint was active; the ER-X selected A while both
routes existed and moved to B after A was withdrawn.

**Limitation.** FRR advertised sequence 0 and did **not** originate a MAC
Mobility extended community in either variant (route extended communities
were `RT:65010:5001 ET:8`). Route selection, FDB replacement, stale-state
removal and forwarding recovery are claimed; MAC Mobility extended-community
origination is explicitly **not** claimed. This is a reference-FRR behavior
limitation for the tested local-MAC move.

**Route scaling.** Real BGP EVPN MAC/IP routes were injected by GoBGP 3.37.0
over the IPv6 session at `PREFIX::5e14`:

| Workload | Inject | Converge | VNI MACs | Remote rows | FDB lines | Withdraw |
|---|---:|---:|---:|---:|---:|---:|
| 10 | 1 s | 1 s | 14 | 13 | 47 | 1 s |
| 100 | 12 s | 1 s | 104 | 103 | 315 | 12 s |
| 1,000 | 124 s | 1 s | 1,004 | 1,003 | 3,015 | 126 s |

At the 1,000-route snapshot `show bgp l2vpn evpn` displayed 1,009 global EVPN
prefixes, the imported VNI held 1,003 MACs, and the bridge/VXLAN had 3,011
FDB lines. With those routes installed, real tenant forwarding remained 3/3
to A and 3/3 to B at 0% loss; `MemAvailable` was 83,248 kB, aggregate PSS
19,951 kB, RSS 23,160 kB, log 12 kB and sampled CPU 4%. After withdrawal the
VNI returned to 4 MACs / 3 remote and the FDB to 14 lines. These are
control-plane/FDB scaling results with a forwarding sanity check, not a
throughput benchmark.

## 13. Target capture and kernel compatibility

The target has no `tcpdump`, `tc`, `ethtool` or `strace`; Python 2.7 with
AF_NETLINK/AF_PACKET is available. A text AF_PACKET helper captured **0**
outer VXLAN frames on both the production-LAN macvlan `mv6` and the VXLAN
interface `vxe6`. This reproduces the Phase V limitation: the macvlan does not
expose the outer frames to AF_PACKET in the namespace, and `vxe6` carries
inner tenant frames rather than outer UDP/4789. Reference-side `tcpdump`
remains the outer-packet evidence; no global library or target utility was
replaced.

Kernel observations rechecked on the physical target:

* `RTNLGRP_TUNNEL` and `RTNLGRP_BRVLAN` membership returned EINVAL, one each,
  non-fatal;
* no ethtool `NETLINK_GENERIC` family, one fallback log;
* one generic-netlink `RTM_NEWLINK` `ENOENT`, non-fatal;
* `recvmsg overrun`: 0; the qemu-user signature is absent on the target;
* `vxe6`: 1,278 RX / 1,235 TX packets, 0 errors, 20 aggregate TX drops
  (counter not attributed to the tested flows);
* kernel OOM/alignment/call-trace/watchdog scan: 0.

No kernel change was made.

## 14. Upstream contribution

The package in `test/research/frr-mips-align/` contains:

* patch 0001: the portable library correction;
* patch 0002: the regression test and test registration;
* `mgmt_align_probe.c`: minimal real-library reproduction;
* README with build/run instructions and observed fault data.

The patches are formatted as upstream commits with a placeholder author and
`Signed-off-by` for maintainer review. No public fork, issue or pull request
was created.

## 15. Cleanup and production restoration

The experimental stack was stopped, `vxres6` and its macvlan/bridge/VXLAN/
tenant were deleted, the chroot proc/dev/log/run mounts were unmounted, and
`/root.dev/vxres-20261129b` and `/tmp/vxres6` were removed. Reference
containers `vxref6a`/`vxref6b`, their host macvlans and the GoBGP/capture
helpers were removed.

| Verification | H0 | After cleanup |
|---|---|---|
| `/config/config.boot` | `92aaf640…c174cd`, 51,840 B | identical |
| Network namespaces | 0 | 0 |
| Experimental interfaces/addresses/processes/staging | none | none |
| Production BGP | 2 neighbors, 1 Established | 2 / 1 |
| IPv4 / IPv6 routes | 11 / 18 (2 BGP) | 11 / 18 (2 BGP) |
| Firewall rules / ipsets | 157 IPv4, 141 IPv6 / 35 | 157 / 141 / 35 |
| `MemAvailable` | 101,012 kB | 102,436 kB |
| NAND free | 127,616 kB | 127,432 kB |
| Kernel OOM/alignment/call-trace/watchdog lines | 0 | 0 |
| Management SSH | working | working |

The counter-inclusive firewall hashes differ because counters changed; rule
counts and ipsets match. No historical snapshot was applied over current
production state. No unresolved cleanup condition remains. Details:
[`evidence/frr-mips-stabilization/physical/cleanup.md`](evidence/frr-mips-stabilization/physical/cleanup.md).

## 16. Evidence and repository state

| Deliverable | Where |
|---|---|
| Upstream status and references | `evidence/frr-mips-stabilization/upstream/` |
| Root cause, probe, gdb, disassembly, UBSan | `evidence/frr-mips-stabilization/alignment/` |
| Build identities and footprint | `evidence/frr-mips-stabilization/build/` |
| Off-device runtime qualification | `evidence/frr-mips-stabilization/offdevice/` |
| Physical baseline, budget, stability | `evidence/frr-mips-stabilization/physical/` |
| Multipoint, withdrawal, mobility | `evidence/frr-mips-stabilization/physical/phase8/`, `phase8-multipoint.md` |
| Route scaling, target capture, kernel observations | `evidence/frr-mips-stabilization/physical/phase9/`, `phase9-scaling.md` |
| Cleanup and production restoration | `evidence/frr-mips-stabilization/physical/cleanup.md` |
| Upstream patches and probe | `test/research/frr-mips-align/` |
| Build harness extension | `test/research/frr-mips-build/` |

Base `9d4d883`; branch `research/frr-mips-stabilization`; final HEAD and
working-tree status are reported with the delivery. `crane.txt` and
unrelated work remain untouched. Raw production configuration, private
addresses, credentials, raw packet captures, large binaries and sysroots are
not committed.
