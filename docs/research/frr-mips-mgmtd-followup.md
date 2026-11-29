# FRR MIPS MGMTd follow-up and final runtime stabilization

**Status:** Phase IV follow-up complete, 2026-11-29.
**Base:** accepted Phase IV head `fa967305eed34cf392f65176c8aaa955ad13d37b` on
`research/frr-mips-feasibility`; base main `38158b2e6cffacb460159af48f38d6561995634b`.
**FRR:** `frr-10.7.1`, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`.
**Evidence classes:** `I` source, `A` automated off-device, `N6` isolated IPv6
namespace. The MIPS results are qemu-user against the host 6.8 kernel with the
EdgeOS 3.0.1 loader/libc. No target-kernel or `H` hardware evidence.

## 1. Preserved baseline

The accepted Phase IV build and runtime were not overwritten:

| Item | Value |
|---|---|
| Baseline build | `/home/vadim/frr-mips-lab/build/frr-vtysh` |
| Baseline staging | `/home/vadim/frr-mips-lab/stage/rootfs` |
| Baseline identity manifest | [`build/frr-baseline-identities.txt`](evidence/evpn-mips/phase-iv-followup/build/frr-baseline-identities.txt) |
| Baseline configure args | [`build/baseline-configure-args.txt`](evidence/evpn-mips/phase-iv-followup/build/baseline-configure-args.txt) |
| Variant build | `/home/vadim/frr-mips-lab/build/frr-vtysh-mgmt` |
| Variant staging | `/home/vadim/frr-mips-lab/stage/rootfs-mgmt` |

The baseline and mgmtd variant binaries differ by 4-8 bytes in size, consistent
with embedded build paths/configure strings and distinct file hashes/sizes; both come
from the same FRR source and dependency closure. The variant hashes and size
deltas are in
[`build/variant-identities.txt`](evidence/evpn-mips/phase-iv-followup/build/variant-identities.txt).

## 2. MGMTd architecture and build result

FRR 10.7.1 builds and installs `mgmtd` **unconditionally** in
`mgmtd/subdir.am`. `--disable-mgmtd` does not remove the daemon or its
`libmgmt_be_nb` dependency; it only sets the `MGMTD` automake conditional and
changes the unused `HAVE_MGMTD` define. In this tree `HAVE_MGMTD` is not referenced by C/H sources; the test client is gated by `HAVE_MGMTD_TESTC` (`mgmtd/mgmt_main.c`, `mgmtd/mgmt_vty.c`), not zebra or vtysh.
The accepted baseline therefore already contained `mgmtd` and
`libmgmt_be_nb`; it was not a "no-mgmtd binary" build.

A coherent `--enable-mgmtd` variant was built from the same commit and dependency
closure:

| Item | Baseline | Variant |
|---|---|---|
| Configure | `--disable-mgmtd` | `--enable-mgmtd` |
| `HAVE_MGMTD` | undefined | `1` |
| `MGMTD_TRUE` | disabled | enabled |
| mgmtd payload | present | present |
| bgpd/zebra/vtysh/mgmtd/staticd | same source/config otherwise | same source/config otherwise |

`mgmtd` is a frontend/backend broker:

* `mgmtd_fe.sock` frontend socket and `mgmtd_be.sock` backend socket under the
  FRR runtime directory;
* mgmtd starts its FE client/VTY first, then the BE adapter, so it reads
  `/etc/frr/<daemon>.conf` and `mgmtd.conf` before backend connections;
* zebra calls `mgmt_be_client_create("zebra", ...)` unconditionally and
  registers as backend client 1;
* vtysh has `VTYSH_MGMTD` command flags and a mgmtd VTY socket;
* mgmtd loads built-in YANG modules and the runtime YANG files; it links
  `libmgmt_be_nb`, `libfrr`, `libyang`, `libjson-c`, `libatomic`, `librt`,
  `libpthread` and libc.

Required runtime additions for mgmtd: `mgmtd`, `libmgmt_be_nb.so.0`, the
existing YANG tree, `mgmtd.conf` and the per-daemon config files. `staticd` is
built by the coherent configuration and can be included in the staged payload;
it is not required for a basic EVPN control-plane session.

## 3. SIGBUS diagnosis

The SIGBUS is reproducible with both the accepted baseline and the coherent
`--enable-mgmtd` variant. It occurs when zebra registers with mgmtd and starts
operational-data notifications.

GDB/gdbstub capture:

```text
Thread 1 received signal SIGBUS
#0 mgmt_msg_send_msg (... len=233 ...) at lib/mgmt_msg.c:330
330     mhdr->len = mlen;
#1 msg_conn_send_msg
#2 be_client_send_native_msg
#3 __send_notification
#4 mgmt_be_send_ds_replace_notification
#5 oper_walk_done
#6 nb_oper_walk
#7 timer_walk_continue
=> 0x2b3909d4 <mgmt_msg_send_msg+216>: sw s6,4(v0)
   v0 = 0x55a325f5, s6 = 0x000000f1
```

The fault address is `v0 + 4`, not 4-byte aligned. `si_addr` was
`0x55a32599`/`0x55a32591` in the FRR signal logs; the low bits are unaligned.
The source appends `struct mgmt_msg_hdr` at `STREAM_DATA(s) + s->endp`. The
append point is not guaranteed 4-byte aligned after a payload whose length is
not a multiple of 4. The compiler emits a direct 32-bit `sw` for
`mhdr->len = mlen`; MIPS o32 strict alignment therefore raises SIGBUS.

This is not:

* a build-configuration inconsistency: the coherent variant faults at the same `mgmt_msg_send_msg` store (retained backtrace);
* an ABI or floating-point mismatch: the ELF/loader/libc closure is valid;
* an ordinary "all SIGBUS on MIPS is alignment" assumption: the instruction,
  registers and source line establish the unaligned store.

Native x86_64 FRR 10.7.1 with the same mgmtd/zebra configuration stays alive,
logs `zebra registers with mgmtd (client-id: 1)` and does not fault. x86
tolerates the unaligned store; MIPS does not.

The smallest relevant correction is to write the header through a local
`struct mgmt_msg_hdr` and `memcpy()` (GCC lowers this to `swl/swr` on MIPS) or
to write the eight bytes byte-wise. The correction is documented here but was
not adopted into the accepted baseline and was not runtime-qualified. No
permanent FRR fork is created.

## 4. Runtime and management results

`mgmtd` alone is stable with the EdgeOS loader/libc:

| Check | Result |
|---|---|
| Start with baseline/variant mgmtd | PASS |
| `mgmtd.vty`, `mgmtd_fe.sock`, `mgmtd_be.sock` | PASS |
| `vtysh -d mgmtd -c "show version"` | PASS, FRR 10.7.1 |
| 12 s steady state | PASS: RSS flat 25,080 kB; log flat 519 bytes |
| Restart | PASS: new pid, sockets and vtysh |
| Zebra backend registration | FAIL: SIGBUS in `mgmt_msg_send_msg` |

The full management stack cannot be qualified: starting zebra against mgmtd
triggers the alignment fault above. A process remaining alive is not taken as
proof that the management interfaces are complete; the frontend works, the
zebra backend path does not.

The stable off-device baseline therefore remains **zebra + bgpd + vtysh without
a live mgmtd**. This is a limitation, not a rejection of the accepted BGP/EVPN
control-plane results.

## 5. Revalidation with the coherent build

The coherent `--enable-mgmtd` build was run in the stable no-mgmtd mode and
peered with the native IPv6 FRR reference:

| Check | Result |
|---|---|
| IPv6 BGP session | PASS, Established |
| IPv6 unicast exchange | PASS |
| EVPN type 2 MAC-only | PASS |
| EVPN type 2 MAC/IP (global + link-local IP) | PASS |
| EVPN type 3 IMET | PASS |
| IPv6 VTEP next hop / RD / RT / ET | PASS, RD 10.0.0.2:2, RT 65002:100 |
| Type 2 withdrawal | PASS: four prefixes -> one type 3 |
| Type 2 restore | PASS: four prefixes restored |
| GoBGP independent result | preserved from accepted Phase IV evidence; not rerun |
| VNI import / FDB / forwarding | NOT DEMONSTRATED |

The variant bgpd received four EVPN prefixes and retained them through the
withdrawal/recovery sequence. This repeats the essential accepted protocol
milestone with the coherent build; it does not add local MAC origination or
dataplane qualification. Evidence:
[`bgp/revalidation-summary.txt`](evidence/evpn-mips/phase-iv-followup/bgp/revalidation-summary.txt) and
[`bgp/revalidation-withdraw.txt`](evidence/evpn-mips/phase-iv-followup/bgp/revalidation-withdraw.txt).

## 6. Footprint and resource corrections

### 6.1 Deployment footprint

| Artifact | Bytes |
|---|---:|
| Accepted minimal stripped deployment | 19,286,108 |
| Accepted minimal stripped compressed tar | 5,673,121 |
| mgmtd-enabled minimal unstripped (63 files) | 52,180,322 |
| mgmtd-enabled minimal stripped (63 files) | 20,181,074 |
| mgmtd-enabled minimal stripped compressed tar | 5,924,302 |
| mgmtd-enabled delta over accepted minimal | 894,966 |

The delta is accounted for by `mgmtd` (396,764 stripped), `staticd` (266,436
stripped) and `libmgmt_be_nb.so.0` (231,744 stripped), plus the `libmgmt_be_nb.so.0` symlink (22 bytes). YANG remains 528,621 bytes. The 19,286,108-byte figure is a measured
minimal deployment for the previously tested configuration; it is **not** a
complete production FRR installation. Full table:
[`resource/footprint-mgmtd-corrected.txt`](evidence/evpn-mips/phase-iv-followup/resource/footprint-mgmtd-corrected.txt).

### 6.2 Guest and process memory

FRR `show memory` "Total heap allocated" is the guest allocator's mallinfo, not
complete process memory. `/proc/<pid>/smaps_rollup` is qemu-user's host process
for MIPS and includes emulator code, translated code caches and guest mappings;
it is not ER-X RSS.

| Component | Guest heap | qemu RSS/PSS | Threads/fds |
|---|---:|---:|---:|
| MIPS mgmtd only | 3,104 KiB | 25,048 / 25,044 kB | 2 / 16 |
| MIPS coherent bgpd | 5,856 KiB | 31,104 / 31,100 kB | 5 / 22 |
| MIPS coherent zebra | 3,252 KiB | 27,300 / 23,270 kB | 7 / 38 |
| Accepted MIPS bgpd baseline | 5,988 KiB | 31,208 / 31,204 kB | 5 / 24 |
| Accepted MIPS bgpd, 1,000 EVPN routes | 6,384 KiB | 31,724 / 31,720 kB | 5 / 24 |
| Accepted MIPS bgpd after withdrawal | 5,924 KiB | 31,856 / 31,852 kB | 5 / 23 |
| Native x86 bgpd baseline | — | 18,212 / 14,212 kB | 4 / 26 |
| Native x86 bgpd, 1,000 routes | — | 18,736 / 14,707 kB | 4 / 26 |

Unit reconciliation for the accepted values:

* 5,988 KiB = 5.84765625 MiB = 6,131,712 bytes = 6.132 MB (decimal);
* 6,384 KiB = 6.234375 MiB = 6,537,216 bytes = 6.537 MB;
* 5,924 KiB = 5.78515625 MiB = 6,066,176 bytes = 6.066 MB;
* qemu 31,208 kB (Linux KiB) = 30.4765625 MiB = 31,956,992 bytes = 31.957 MB.

The 1,000-route measurement is a **global EVPN RIB** allocation experiment, not
a qualified 1,000-entry hardware forwarding capacity. No native ER-X RSS,
flash, convergence or forwarding measurement exists.

## 7. QEMU netlink boundary

The qemu syscall trace separates socket families:

```text
socket(PF_NETLINK,SOCK_RAW,NETLINK_ROUTE) = 12   bind OK
socket(PF_NETLINK,SOCK_RAW,NETLINK_ROUTE) = 13   bind OK
socket(PF_NETLINK,SOCK_RAW,NETLINK_ROUTE) = 14   bind OK
socket(PF_NETLINK,SOCK_RAW,NETLINK_ROUTE) = 15   bind OK
socket(PF_NETLINK,SOCK_RAW,NETLINK_GENERIC) = -1 errno=120 (Protocol not supported)
sendmsg(13/14/15, ...) = -1 errno=122 (Operation not supported)  [selected calls]
```

* `NETLINK_ROUTE` sockets are created and bound; many route/link messages
  succeed.
* `NETLINK_GENERIC` is unavailable at socket creation under qemu-user. This
  disables the generic-netlink command socket used for ethtool/SRv6/MPLS link
  settings (`zebra/kernel_netlink.c:1709`; `zebra/ge_netlink.c` is the consumer), and explains the "generic-netlink-cmd"
  errors.
* Selected `sendmsg` calls on `NETLINK_ROUTE` sockets return `EOPNOTSUPP`.
  Native x86 FRR on the same host/container kernel also logs a generic-netlink
  `RTM_GETADDR` `EOPNOTSUPP`, so that class is not uniquely MIPS/qemu.
* The AF_BRIDGE FDB path (`RTM_NEWNEIGH`/`RTM_DELNEIGH`, `NDA_*`, `NTF_SELF`)
  was **not exercised**. A generic-netlink failure is not evidence that FDB
  programming is blocked. Successful MIPS daemon execution, ZAPI, EVPN RIB
  processing and FDB/VXLAN forwarding remain distinct capability levels.

Raw trace excerpt:
[`netlink/qemu-netlink-strace.txt`](evidence/evpn-mips/phase-iv-followup/netlink/qemu-netlink-strace.txt).

## 8. IPv6 transport and next-hop clarification

The `update-source veth-m` requirement is an ordinary FRR peer-interface
association, not a MIPS portability defect. FRR's MP_REACH parser resolves a
directly connected IPv6 link-local next hop through `peer->nexthop.ifp` (`bgp_attr.c:2961`); when bgpd was
started before zebra had learned the veth, the peer interface was absent and
FRR logged:

```text
sent a v6 LL next-hop and there's no peer interface information. Hence, withdrawing
Attribute MP_REACH_NLRI, parse error - treating as withdrawal
```

Native FRR has the same code path and the same requirement when zebra has not learned the peer interface. The
experimental topology/startup order exposed it; `update-source` supplied the
interface association. `no bgp ebgp-requires-policy` is a deliberate
laboratory-only simplification; reference configurations should use explicit
IPv6 import/export policy. The BGP session source, global peer address,
link-local scope, IPv6 unicast next-hop encoding and EVPN VTEP next-hop
encoding remain distinct layers; EVPN VTEP next hops are IPv6 in this record.

## 9. Ownership terminology and disposition

The EdgeOS 3.0.1 stack is **imi + nsm + ribd plus Quagga-family protocol
daemons**, with `bgpd` containing `bgp_nsm.c`. It does not run an ordinary
upstream Zebra daemon. NSM is a Zebra-derived kernel-route/FDB manager; RIBD
owns RIB behavior; the Quagga bgpd talks to NSM.

Conclusions preserved:

* FRR Zebra and the EdgeOS stack may share kernel protocol identifiers and
  netlink state; separate PID/VTY sockets are not networking-state isolation.
* A single pre-existing `proto 11` route surviving FRR zebra start/stop is a
  limited control, not proof of safe coexistence.
* Native FRR in a dedicated network namespace remains the preferred next
  architecture investigation. It is preliminary, not approved production
  architecture.

Additional namespace prerequisites to verify:

* target kernel `CONFIG_NET_NS` and veth support;
* IPv6 underlay connectivity into the namespace;
* local VTEP reachability and source-address selection;
* bridge and VXLAN ownership, including who creates/deletes them;
* tenant interface attachment/movement and MTU;
* EdgeOS IMI behavior for interfaces moved or recreated in a namespace;
* hardware-offload implications (none assumed).

No production namespace integration was implemented.

## 10. Proposed Phase V hardware qualification

Use a spare ER-X and a native Linux reference VTEP. Do not use the production
ER-X. Gates:

| Gate | Content |
|---|---|
| H0 | Baseline target ABI, firmware, memory, storage, routing and FDB capture |
| H1 | Temporary staged deployment and native ELF execution; no daemon replacement |
| H2 | Complete daemon initialization and stable management communication |
| H3 | IPv6 BGP and EVPN control-plane operation |
| H4 | Vendor-kernel bridge/VXLAN FDB programming |
| H5 | Native IPv6 VXLAN forwarding |
| H6 | Memory, CPU, storage and convergence characterization |
| H7 | Shutdown, cleanup and restoration of baseline state |

H2 must explicitly choose a tested management mode: no-mgmtd stable baseline or
a verified alignment-corrected mgmtd build. A dedicated namespace is preferred
for the first experiment, subject to actual target kernel support verification.

Stop conditions: any production routing/FDB change, uncontrolled route
deletion, memory exhaustion, NAND pressure, missing rollback, or a requirement
to disable a safety check. Restoration must include routes, interfaces, FDB,
daemons, startup state and configuration.

## 11. Remaining blockers

* Full mgmtd+zebra management stack: blocked by the demonstrated unaligned
  `mgmt_msg_hdr` store on strict-alignment MIPS; the research patch is not
  adopted or runtime-qualified.
* Target-kernel execution, ER-X RSS/flash, forwarding and coexistence remain
  unmeasured.
* `NETLINK_GENERIC` creation and selected `NETLINK_ROUTE` messages return
  `EOPNOTSUPP` under qemu; AF_BRIDGE/FDB and VXLAN forwarding are unqualified.
* The 1,000-route result is a global EVPN RIB experiment, not forwarding
  capacity.
* Host Python 3.8 and the Debian 9 crossenv remain build-only requirements.

## 12. Evidence

Follow-up evidence:
[`docs/research/evidence/evpn-mips/phase-iv-followup/`](evidence/evpn-mips/phase-iv-followup/).
The accepted Phase IV record remains
[`frr-mips-feasibility.md`](frr-mips-feasibility.md).
