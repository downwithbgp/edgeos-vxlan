# Native MIPS FRRouting feasibility and IPv6 EVPN operation

**Status:** Phase IV research complete on `research/frr-mips-feasibility`, 2026-11-29.
**Base:** `origin/main` `38158b2e6cffacb460159af48f38d6561995634b` (PR #15 merge).
**Target:** EdgeRouter X (`ER-e50`), EdgeOS 3.0.1, Linux `4.14.54-UBNT`,
MIPS32_R2 little-endian, 256 MB RAM / 256 MB NAND.
**Evidence classes:** `I` source inspection, `A` automated off-device, `N6` isolated
IPv6-only namespace. No `H` hardware evidence and no target-kernel execution. The
MIPS protocol evidence is qemu-user executing against the host 6.8 kernel with the
EdgeOS 3.0.1 userspace loader/libc; it is not ER-X execution.

## 1. Result

FRR 10.7.1 was cross-built for the EdgeOS 3.0.1 `mipsel` ABI, staged with a
target-compatible dependency closure, dynamically loaded through the actual
EdgeOS 3.0.1 loader/libc, and executed under `qemu-mipsel-static` in isolated
network namespaces.

The following were demonstrated end to end:

* `bgpd`, `zebra` and `vtysh` are valid ELF32 little-endian MIPS32r2, o32,
  hard-float FPXX objects with interpreter `/lib/ld.so.1`.
* Every required `GLIBC_*` symbol version is at most `GLIBC_2.19`; the target
  libc exports through `GLIBC_2.24`.
* MIPS `zebra` initializes, opens netlink, creates `zserv.api` and its VTY
  socket, and answers `show version`, `show interface` and `show memory`.
* MIPS `bgpd` connects to zebra over ZAPI, establishes an IPv6-only eBGP
  session with native FRR 10.7.1, and exchanges IPv6 unicast routes.
* MIPS `bgpd` receives, decodes and maintains EVPN type 3 (IMET), type 2
  MAC-only, and type 2 MAC/IP routes with IPv6 VTEP next hops, RD/RT and
  Ethernet-tag extended communities.
* Type 2 and type 3 withdrawals appear in the MIPS RIB and as `MP_UNREACH` on
  the wire; restoring the interfaces restores the routes.
* GoBGP 3.37.0 is an independent second control-plane peer; MIPS `bgpd`
  received its EVPN type 2/3 routes, including a 1,000-route scaling run.
* The minimal stripped deployment is 19,286,108 bytes (60 files,
  5,673,121-byte compressed archive); guest `bgpd` heap grew from 5,988 KiB at
  baseline to 6,384 KiB at 1,000 EVPN routes.

Not demonstrated, and not claimed:

* execution on the ER-X vendor kernel or hardware;
* MIPS-controlled VXLAN FDB programming or packet forwarding;
* VNI import and FDB ownership in a production EdgeOS namespace;
* safe coexistence with EdgeOS `nsm`/`ribd`/Quagga;
* ER-X native RSS, flash or convergence measurements;
* a production package, service integration or release.

## 2. Baseline and source identities

| Item | Identity |
|---|---|
| Base `origin/main` | `38158b2e6cffacb460159af48f38d6561995634b` |
| Research branch | `research/frr-mips-feasibility` |
| FRR | tag `frr-10.7.1`, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` |
| FRR GitHub archive | `sha256 6aaf9d89deb94eeda6acceaa6fe48d8cd365d0908231e58f628538ff49696fc4` |
| pcre2 | 10.42, `c33b418e3b936ee3153de2c61cc638e7e4fe3156022a5c77d0711bcbb9d64f1f` |
| json-c | 0.12.1, `989e09b99ded277a0a651cd18b81fcb76885fea08769d7a21b6da39fb8a34816` (GitHub tag archive) |
| libyang | 3.13.6, `5cd5018f39c830f97d70616c003990287ce5e820ae2792763a49e2a1f63af8d6` |
| CMake (host) | 3.31.6, `5a1133ff103c71eb5120e2cc3de922733e7d8a26a98ae716397e8676adb367bf` |
| ncurses | 6.4, `6931283d9ac87c5073f30b6290c4c75f21632bb4fc3603ac8100812bed248159` |
| readline | 8.2, `3feb7171f16a84ee82ca18a36d7b9be109a52c04f492a053331d7d1095007c35` |
| Host Python (build tool) | 3.8.18, `7c5df68bab1be81a52dea0cc2e2705ea00553b67107a301188383d7b57320b16` |

`json-c` note: the S3 `json-c-0.12.1.tar.gz` is a different archive with the
same source version and `sha256 2a136451a7932d80b7d197b10441e26e39428d67b1443ec43bbba824705e1123`.
The build harness uses the GitHub tag archive that matches the earlier spike.

All hashes are in
[`test/research/frr-mips-build/sources.sha256`](../../test/research/frr-mips-build/sources.sha256).
The full source manifest is
[`evidence/evpn-mips/phase-iv/build/source-manifest.txt`](evidence/evpn-mips/phase-iv/build/source-manifest.txt).

## 3. Target ABI

The retained EdgeOS 3.0.1 ER-e50 rootfs
(`EdgeRouter.ER-e50.v3.0.1.5862409.250924.1407`) was inspected directly.
Artifact hashes are in
[`target-artifacts.sha256`](evidence/evpn-mips/phase-iv/elf/target-artifacts.sha256).

| Property | Target evidence |
|---|---|
| ELF | ELF32, two's-complement little-endian, MIPS R3000 |
| ABI flags | `noreorder, pic, cpic, o32, mips32r2` |
| FP ABI | hard float, FPXX (`Hard float (32-bit CPU, Any FPU)`) for libc, bash, bgpd; busybox is FP64 |
| Interpreter | `/lib/ld.so.1` -> `/lib/mipsel-linux-gnu/ld-2.24.so` |
| libc | Debian GLIBC `2.24-11+deb9u4`; exports through `GLIBC_2.24` |
| Threads/TLS | NPTL `libpthread-2.24.so`, `libdl-2.24.so` |
| CPU | MIPS32r2; packaged module vermagic `MIPS32_R2 32BIT` |

The cross environment is Debian 9.13 with `mipsel-linux-gnu-gcc` 6.3.0,
binutils 2.28 and a glibc 2.24 sysroot. GCC 6.3 defaults to
`-march=mips32r2 -mabi=32 -mhard-float -mfpxx -mllsc`; its sysroot libc is
also FPXX. This matches the target libc/bgpd ABI. The cross kernel headers are
4.9.25; the target kernel is 4.14.54. Older headers are acceptable for this
userspace build but do not qualify target-kernel behavior.

Full evidence:
[`target-abi.txt`](evidence/evpn-mips/phase-iv/elf/target-abi.txt).

## 4. Compilation blocker and resolution

The previously reported `--disable-vtysh` failure was reproduced with the
documented configure invocation. `make` stops at `lib/vty.c`:

```text
lib/vty.c:154:13: error: 'VTYSH_READ' undeclared
lib/vty.c:2933:7: error: 'VTYSH_READ' undeclared
lib/vty.c:2934:7: error: 'VTYSH_WRITE' undeclared
lib/vty.c:2974:7: error: 'VTYSH_SERV' undeclared
lib/vty.c:101:12: warning: 'vtysh_flush' used but never defined
```

Root cause: `enum vty_event` puts `VTYSH_SERV/READ/WRITE` under `#ifdef VTYSH`
(lines 68-72), and the vtysh implementation including `vtysh_flush` is under a
large `#ifdef VTYSH` block (1998-2385), while call sites and `case` labels are
unconditional. The same code is present in upstream `master` fetched
2026-11-29. `--disable-vtysh` is therefore a broken upstream configuration, not
a CPU, ABI, glibc or cross-compilation failure.

Resolution, without modifying FRR:

1. Cross-build ncurses 6.4 and readline 8.2 for `mipsel`.
2. Configure with `--enable-vtysh`; `VTYSH` is defined and `lib/vty.c` compiles.
3. Build a host Python 3.8.18 because Debian 9's Python 3.5 cannot parse the
   f-string-based `python/xref2vtysh.py` used by FRR's xref generation.

No FRR source patch and no permanent fork are required. The exact logs are in
[`build/frr-novtysh-make.log`](evidence/evpn-mips/phase-iv/build/frr-novtysh-make.log)
and
[`build/frr-vtysh-make-py38.log`](evidence/evpn-mips/phase-iv/build/frr-vtysh-make-py38.log).

## 5. Build result and ELF/ABI closure

Configure options (research build):

```text
--host=mipsel-linux-gnu --build=x86_64-linux-gnu
--prefix=/usr --sysconfdir=/etc/frr --localstatedir=/var
--sbindir=/usr/lib/frr --libdir=/usr/lib/mipsel-linux-gnu
--enable-vtysh --enable-user=root --enable-group=root
--disable-capabilities --disable-doc --disable-watchfrr --disable-mgmtd
--disable-ospfapi --disable-ospfd --disable-ospf6d --disable-ripd
--disable-ripngd --disable-isisd --disable-pimd --disable-pbrd
--disable-nhrpd --disable-ldpd --disable-eigrpd --disable-babeld
--disable-vrrpd --disable-bfdd --disable-pathd --disable-fabricd
--disable-protobuf --with-crypto=internal
```

`--enable-user=root` is a research convenience for the lab rootfs; a production
deployment would use the `frr` user and capabilities. Capabilities are disabled
to avoid an additional libcap cross-build; EVPN operation does not require them.

Produced objects:

| Object | Unstripped | Stripped | Debug delta |
|---|---:|---:|---:|
| `bgpd` | 14,125,768 | 4,159,780 | 9,965,988 |
| `zebra` | 7,654,212 | 2,193,140 | 5,461,072 |
| `vtysh` | 13,735,772 | 5,304,740 | 8,431,032 |
| `libfrr.so.0.0.0` | 7,750,996 | 2,317,480 | 5,433,516 |
| `libyang.so.3.9.14` | 1,670,900 | 1,593,652 | 77,248 |
| `libjson-c.so.2.0.2` | 122,900 | 42,724 | 80,176 |
| `libpcre2-8.so.0.11.2` | 399,008 | 389,072 | 9,936 |
| `libreadline.so.8.2` | 935,264 | 309,612 | 625,652 |
| `libncursesw.so.6.4` | 256,552 | 231,068 | 25,484 |
| `libtinfow.so.6.4` | 176,848 | 162,700 | 14,148 |

All are ELF32 LSB MIPS32r2, o32, hard-float FPXX, interpreter `/lib/ld.so.1`.
RUNPATH is `/usr/lib/mipsel-linux-gnu:/usr/mipsel-linux-gnu/lib`; the second
path is a build-tree convenience and the first is the deployment path.

Runtime closure resolved through the actual EdgeOS loader:

```text
bgpd:   libfrr.so.0, libm.so.6, libyang.so.3, libjson-c.so.2,
        libatomic.so.1, librt.so.1, libpthread.so.0, libc.so.6,
        libcrypt.so.1, libdl.so.2, libpcre2-8.so.0
zebra:  libfrr.so.0, libyang.so.3, libjson-c.so.2, libatomic.so.1,
        librt.so.1, libpthread.so.0, libc.so.6, libcrypt.so.1,
        libdl.so.2, libm.so.6, libpcre2-8.so.0
vtysh:  libfrr.so.0, libreadline.so.8, libyang.so.3, libjson-c.so.2,
        libatomic.so.1, librt.so.1, libpthread.so.0, libc.so.6,
        libcrypt.so.1, libdl.so.2, libm.so.6, libncursesw.so.6,
        libtinfow.so.6, libpcre2-8.so.0
```

No unresolved library was reported. `LD_BIND_NOW=1` version/help runs succeeded
for `bgpd`, `zebra` and `vtysh`. The highest required GLIBC symbol version
across the closure is `GLIBC_2.19`, below the target's `GLIBC_2.24`.

Evidence:
[`elf-inventory.txt`](evidence/evpn-mips/phase-iv/elf/elf-inventory.txt),
[`glibc-versions.txt`](evidence/evpn-mips/phase-iv/elf/glibc-versions.txt),
[`dependency-identities.txt`](evidence/evpn-mips/phase-iv/elf/dependency-identities.txt).

## 6. Runtime environment and isolation

| Item | Value |
|---|---|
| Emulator | `qemu-mipsel-static` 8.2.2 (Ubuntu `1:8.2.2+ds-0ubuntu1.18`) |
| Host kernel | 6.8.0-149-generic (Ubuntu) |
| Guest libc/loader | EdgeOS 3.0.1 `glibc 2.24-11+deb9u4`, `/lib/ld.so.1` |
| Runtime | chroot into a staged rootfs, `ip netns` per experiment |
| Isolation | dedicated netns, no host addresses, no external BGP peers |

The namespace topology used `veth` pairs between `mips`, `native` and `ctl`
namespaces with documentation IPv6 prefixes (`2001:db8::/32`). IPv4 addresses
were removed from the experiment interfaces; the BGP transport, EVPN next hops
and VXLAN outer addresses are all IPv6. The dotted-decimal BGP router ID is a
32-bit identifier, not an IPv4 connectivity requirement.

`qemu-user` runs guest syscalls against the host kernel. It is not the ER-X
vendor kernel, and a successful result here does not qualify Linux 4.14.54-UBNT.

## 7. Daemon initialization and ZAPI

MIPS `zebra` starts in the netns, opens netlink sockets, creates
`/var/run/frr/zserv.api`, `zebra.vty` and a PID file, and serves:

```text
show version
show interface brief
show memory
```

MIPS `bgpd` starts, creates `bgpd.vty`, connects to `zserv.api`, and zebra logs:

```text
client 28 says hello and bids fair to announce only bgp routes vrf=0
```

`ss -xp` shows established `zserv.api` Unix sockets for the bgpd and zebra
processes. This is ZAPI communication between the MIPS binaries.

The `--disable-mgmtd` build has a known defect: zebra's northbound backend
client retries against a missing mgmtd and emits a notification loop. Starting
the `mgmtd` binary from the same `--disable-mgmtd` build caused a zebra SIGBUS
in `mgmt_msg_send_msg`; that combination is unsupported and was not used. The
working baseline is zebra+bgpd+vtysh without mgmtd. This is an upstream build
configuration limitation, not a MIPS ABI failure.

Other emulator observations:

* `generic-netlink-cmd` sockets return `EOPNOTSUPP`; zebra logs
  `netlink_send_msg error: Operation not supported`.
* Zebra occasionally logs `netlink-dp-in recvmsg overrun: Invalid argument`.
* Starting zebra detached with `docker exec -d` (not a shell background job)
  was required for process survival; the daemons themselves are not inherently
  unstable.
* `zebra` does not have the target NSM `-k/--keep_kernel` option; see §12.

## 8. IPv6 BGP and EVPN operation

### 8.1 Session

| Item | MIPS | Native reference |
|---|---|---|
| AS | 65001 | 65002 |
| Router ID | 10.0.0.1 | 10.0.0.2 |
| Transport | `2001:db8:1::1` | `2001:db8:1::2` |
| Address families | IPv6 unicast, L2VPN EVPN | IPv6 unicast, L2VPN EVPN |
| Vendor | MIPS FRR 10.7.1 under qemu | x86_64 FRR 10.7.1 |

`neighbor ... update-source veth-m` is required on MIPS for FRR to associate
the directly connected peer with an interface and accept a link-local IPv6
next hop. Without it, FRR logs:

```text
sent a v6 LL next-hop and there's no peer interface information. Hence, withdrawing
Attribute MP_REACH_NLRI, parse error - treating as withdrawal
```

FRR 10.x also enables `bgp ebgp-requires-policy` by default; without a policy
or `no bgp ebgp-requires-policy`, eBGP advertises/receives nothing and the
summary shows `(Policy)`.

With both corrections the MIPS RIB contains the native IPv6 prefix:

```text
*>  2001:db8:100::/64
    fe80::...       0 65002 i
```

### 8.2 EVPN routes received by MIPS

Native FRR advertised VNI 100 (`vxlan100`, local VTEP `2001:db8:1::2`) and a
tenant MAC `02:00:00:00:01:01` with IPv6 endpoint `2001:db8:200::1`. MIPS
`bgpd` displayed:

```text
Route Distinguisher: 10.0.0.2:2
*>  [2]:[0]:[48]:[02:00:00:00:01:01]
                  2001:db8:1::2   0 65002 i  RT:65002:100 ET:8
*>  [2]:[0]:[48]:[02:00:00:00:01:01]:[128]:[2001:db8:200::1]
                  2001:db8:1::2   0 65002 i  RT:65002:100 ET:8
*>  [2]:[0]:[48]:[02:00:00:00:01:01]:[128]:[fe80::ff:fe00:101]
                  2001:db8:1::2   0 65002 i  RT:65002:100 ET:8
*>  [3]:[0]:[128]:[2001:db8:1::2]
                  2001:db8:1::2   0 65002 i  RT:65002:100 ET:8
```

The type 3 PMSI tunnel type 6 (ingress replication), VXLAN encapsulation and
IPv6 VTEP next hop were decoded on the wire. The type 2 MAC/IP route with the
tenant link-local address was also received; it is a valid additional NLRI.

### 8.3 Withdrawal and recovery

| Action | MIPS EVPN RIB |
|---|---|
| Baseline | 4 prefixes (type 2 MAC-only, two type 2 MAC/IP, type 3) |
| `ten-n` down | 1 prefix (type 3 remains) |
| `ten-n` up + tenant ND | 4 prefixes restored |
| `vxlan100` down | 0 prefixes |
| `vxlan100` up | 4 prefixes restored |

The capture contains `MP_UNREACH` frames for the three type 2 routes and for
the type 3 route, and `MP_REACH` frames for the restored routes. See
[`bgp/evpn-withdraw.pcap`](evidence/evpn-mips/phase-iv/bgp/evpn-withdraw.pcap),
[`bgp/bgp-wire-decode.txt`](evidence/evpn-mips/phase-iv/bgp/bgp-wire-decode.txt)
and
[`bgp/withdraw-states.txt`](evidence/evpn-mips/phase-iv/bgp/withdraw-states.txt).

### 8.4 Independent GoBGP control

GoBGP 3.37.0 (AS 65003, IPv6 transport `2001:db8:3::2`) established an EVPN
session with MIPS `bgpd` and originated type 3 and type 2 routes. MIPS
displayed them with RD `10.0.0.3:100`, RT `65003:100`, and IPv6 VTEP
`2001:db8:3::2`. This is an independent control-plane source, not a second
automated FRR VTEP.

## 9. Controls and negative results

| Control | Result | Classification |
|---|---|---|
| Type 2 withdrawal | PASS: three type 2 NLRIs removed, type 3 retained | wire + RIB |
| Type 3 withdrawal | PASS: EVPN table empty, restored on VXLAN up | wire + RIB |
| Session restart/recovery | PASS: native bgpd restart drove MIPS Active then Established; EOR and routes recovered | RIB/log |
| EVPN AF negotiation | INCONCLUSIVE in the short control run: the peer was restarted without EVPN AF, but the session did not re-establish inside the window. The working session's `show bgp neighbor` did show `L2VPN EVPN: advertised and received` | not used as a pass |
| Incompatible RT / VNI import | NOT EXERCISED: MIPS had no VNI import context; global RIB reception is not VNI import | `—` |
| Unreachable VTEP next hop | NOT EXERCISED as a forwarding state; global RIB reception only | `—` |
| MAC mobility extended community | NOT EXERCISED as a distinct test | `—` |
| MIPS-controlled FDB/VXLAN | NOT DEMONSTRATED: zebra netlink limitations under qemu, no VNI import/FDB qualification | `—` |

The distinction is important: **global EVPN RIB reception is not VNI import,
FDB programming, or packet forwarding.** Only reception, decoding, RIB
maintenance and withdrawal were demonstrated on MIPS.

## 10. Resource characterization

Measurements separate native x86_64 reference, qemu process (emulator overhead
included), and guest-visible FRR allocator statistics. QEMU RSS is not an ER-X
memory measurement.

| Workload | MIPS bgpd guest heap | MIPS qemu bgpd RSS/PSS | Native bgpd RSS/PSS |
|---|---:|---:|---:|
| W0 baseline, 4 EVPN routes | 5,988 KiB | 31,208 / 31,204 kB | 18,212 / 14,212 kB |
| W1, 10 routes | 5,988 KiB | 31,216 / 31,212 kB | 18,212 / 14,176 kB |
| W2, 110 routes | 5,988 KiB | 31,272 / 31,268 kB | 18,212 / 14,176 kB |
| W3, 1,000 routes | 6,384 KiB | 31,724 / 31,720 kB | 18,736 / 14,707 kB |
| After 1,000-route withdrawal | 5,924 KiB | 31,856 / 31,852 kB | 18,820 / 14,785 kB |

At W3 the guest allocator showed 1,010 route nodes (109,080 bytes), 2,010 BGP
adjacency-out entries (104,528 bytes), 1,004 EVPN extra-info entries
(36,144 bytes) and 1,005 ancillary route-info entries (44,228 bytes). The
guest heap increase was ~396 KiB; qemu RSS increased ~516 KiB. After all 1,000
GoBGP routes were withdrawn, the guest heap fell ~460 KiB but qemu RSS did not
return to the baseline, consistent with allocator/emulator retention.

Idle CPU samples were 0.0% of one core for both qemu bgpd and native bgpd.
Convergence CPU was not separately measured. Native zebra reference at baseline
was RSS 13,400 kB / PSS 9,069 kB, 7 threads.

Raw data:
[`resource-measurements.txt`](evidence/evpn-mips/phase-iv/resource/resource-measurements.txt),
[`w3-guest-memory-full.txt`](evidence/evpn-mips/phase-iv/resource/w3-guest-memory-full.txt).

## 11. Deployment footprint

| Artifact | Size |
|---|---:|
| Full staged tree (target libs, qemu harness, debug, headers, static libs) | 127,107,755 bytes |
| Minimal unstripped deployment (60 files) | 49,410,360 bytes |
| Minimal stripped deployment (60 files) | 19,286,108 bytes |
| Minimal stripped compressed tar | 5,673,121 bytes |
| Required YANG data | 528,621 bytes |
| New third-party libs (unstripped) | ~3.56 MB |
| New third-party libs (stripped) | ~2.73 MB |

The minimal deployment excludes `mgmtd`, `pim6d`, `staticd`, `fpm_listener`,
`ssd`, `libmgmt_be_nb`, headers, `.a`/`.la`, pkgconfig and debug symbols. The
target already provides libc, libm, libdl, librt, libpthread, libcrypt,
libgcc_s and libatomic; these are not new FRR payload. The new SONAMEs have no
collision with the target's `libjson-c.so.3`, `libpcre.so.3`,
`libreadline.so.7`, `libncurses.so.5`/`libtinfo.so.5`.

Full table:
[`footprint.txt`](evidence/evpn-mips/phase-iv/resource/footprint.txt).

## 12. EdgeOS routing-state ownership

EdgeOS 3.0.1 does **not** run a stock Quagga `zebra`. The target rootfs contains:

* `imi` (interface management), `nsm` (network service manager) and `ribd`
  (RIB daemon), started by systemd units under `/lib/systemd/system/`;
* Quagga-family protocol daemons `bgpd`, `ospfd`, `ospf6d`, `ripd`, `ripngd`;
* no `/usr/sbin/zebra` binary.

`nsm` is Zebra-derived. Its strings include the Zebra netlink paths and the
option:

```text
-k, --keep_kernel  Don't delete old routes which installed by zebra.
```

The target `bgpd` contains `bgp_nsm.c`, `nsm_client_connect`,
`bgp_nsm_recv_l2vpn_add` and related symbols. It talks to NSM, not to FRR's
ZAPI. FRR `bgpd` therefore cannot use the EdgeOS NSM as its dataplane; it needs
FRR `zebra` or an equivalent ZAPI provider.

FRR zebra is a second Zebra-family implementation:

* installs routes with `RTPROT_ZEBRA` (11), the same kernel protocol value used
  by Zebra-family daemons;
* subscribes to `RTMGRP_IPV4_ROUTE`, `RTMGRP_IPV6_ROUTE`, `RTMGRP_LINK`,
  `RTMGRP_NEIGH`, address groups and related `RTNLGRP_*` groups;
* sweeps the RIB at startup (`Sweeping the RIB for stale routes...`);
* has `-a/--allow_delete` (allow other processes to delete zebra routes) and
  `-r/--retain` (retain routes on shutdown), but no `-k/--keep_kernel` option;
* programs FDB entries with `NTF_SELF`, `NTF_MASTER`, `NTF_EXT_LEARNED` and
  bridge master attributes.

Separate PID files and VTY sockets do not isolate kernel route, neighbor or
bridge/FDB ownership. An EVPN-only BGP configuration does not constrain zebra
to EVPN state.

A focused namespace experiment added pre-existing IPv4/IPv6 blackhole routes
with `proto 11`, then started and stopped FRR zebra. The routes survived both
start and stop. This is a limited negative control, not a coexistence proof: it
did not create a route through zebra, did not involve NSM, and did not test
interface/FDB or shutdown cleanup of zebra-installed routes. A static-route
two-zebra experiment was inconclusive because static routes use
`RTPROT_STATIC`, not `RTPROT_ZEBRA`. See
[`ownership/rtprot-zebra-ownership.txt`](evidence/evpn-mips/phase-iv/ownership/rtprot-zebra-ownership.txt)
and
[`ownership/two-zebra-ownership.txt`](evidence/evpn-mips/phase-iv/ownership/two-zebra-ownership.txt).

## 13. Architecture options and recommendation

| Option | Assessment |
|---|---|
| **A. Native FRR in the EdgeOS netns** | Smallest protocol surface, but two Zebra-family writers share routes, interfaces, neighbors and FDB. No demonstrated narrow ownership policy. High risk for the production router. |
| **B. Native FRR in a dedicated netns** | Isolates kernel route/FDB state from EdgeOS NSM. Requires moving or recreating the underlay, bridge, VXLAN and tenant interfaces in the namespace, and verifying IPv6 underlay reachability, MTU and EdgeOS configuration interaction. Best first architecture to qualify. |
| **C. Replace the EdgeOS routing stack** | Large integration project: Vyatta config, NSM/RIBD/IMI, hardware and lifecycle. Not justified by the current evidence. |
| **D. External control plane + local agent** | Prior research found no existing investigated FRR 10.7.1 interface that provides the full bidirectional local-MAC/FDB synchronization without a custom agent. Not selected. |

**Recommendation:** proceed with **B (dedicated network namespace)** for the
next bounded qualification, preserving the EdgeOS stack. Treat A as viable only
after a demonstrated ownership boundary and failure-recovery design for
`nsm`/`ribd`, interface lifecycle, FDB and route cleanup. Do not treat a
successful MIPS build or qemu EVPN RIB as authorization for production
installation.

## 14. Preliminary ER-X resource budget

Facts: 256 MB physical RAM and 256 MB NAND; ER-X MT7621 dual-core 880 MHz;
measured guest bgpd heap ~6.4 MB at the tested 1,000-route state; minimal
stripped FRR payload ~19.3 MB (5.7 MB compressed). The zebra guest heap was not
retained in the W-series measurements.

Estimates/unknowns: the actual EdgeOS baseline (kernel, NSM/RIBD/IMI, Quagga,
conntrack, slab, packet buffers, filesystem cache) was not measured. QEMU RSS
(~32 MB) is not an ER-X number. A physical installation must measure:

1. `free`, `/proc/meminfo`, `MemAvailable`, slab and kernel memory at idle and
   after configuration load;
2. RSS/PSS/private-dirty for every FRR daemon and the existing routing stack;
3. peak and steady-state memory during EVPN convergence and withdrawal;
4. NAND free space, filesystem type, write amplification and log growth;
5. boot time, daemon start order, restart and rollback;
6. forwarding rate, MTU/PMTUD and FDB behavior.

No production installation should be approved from the staged file size alone.

## 15. Physical ER-X qualification plan (proposed, not executed)

Use a spare ER-X and a native Linux reference VTEP; do not use the production
home router.

1. Confirm the exact firmware ABI (`readelf -h/-A`, loader, glibc symbols) on
   the spare device.
2. Record baseline CPU, memory, slab, flash, routing and FDB state.
3. Deploy the staged closure to a temporary directory; use a dedicated
   netns or a documented ownership boundary. Do not replace EdgeOS daemons.
4. Verify dependency resolution and `bgpd`/`zebra`/`vtysh` startup.
5. Establish IPv6 BGP and EVPN; verify type 2/3 reception, withdrawal and FDB
   programming.
6. Verify actual VXLAN forwarding and ND with the Linux reference VTEP.
7. Measure RSS/PSS, CPU, flash and convergence; compare with the budget.
8. Exercise restart, crash recovery and removal/rollback.
9. Stop immediately on route/FDB loss outside the experiment namespace, memory
   exhaustion, NAND pressure or an unexplained EdgeOS state change.

Stop conditions: production routing/FDB change, uncontrolled route deletion,
kernel-module or userspace replacement, missing rollback, or any requirement to
disable a safety check.

## 16. Remaining blockers and limitations

* No ER-X target-kernel or hardware execution; all target-kernel claims remain
  source-derived or deferred.
* `--disable-mgmtd` leaves a northbound notification loop; running mgmtd with
  that build caused a zebra SIGBUS. A supported mgmtd configuration is not yet
  qualified, and mgmtd would add footprint.
* QEMU-user returns `EOPNOTSUPP` for generic netlink and shows netlink overrun
  messages; MIPS zebra VNI/FDB/VXLAN programming is not qualified.
* MIPS `bgpd` needs `update-source` for a directly connected link-local IPv6
  next hop; this is a configuration requirement, not an ABI fix.
* `bgp ebgp-requires-policy` is a FRR 10 default; an explicit policy or
  `no bgp ebgp-requires-policy` is required for eBGP.
* Host Python 3.8 is required for FRR's xref tooling on Debian 9; this is
  build-only.
* The cross kernel headers are 4.9.25; the target kernel is 4.14.54-UBNT.
* The exact target firmware glibc is `2.24-11+deb9u4`; the cross sysroot is
  `2.24-10`. Symbol-version compatibility was verified; patch-level behavior
  was not.
* No production package, service unit, installer or release change was made.

## 17. Reproduction

Build:

```bash
docker run --rm -it \
  -v "$PWD:/repo" -v "$MIPS_SRC:/mips-src:ro" -v "$FRR_SRC:/frr-src:ro" \
  lochnair/debian-crossenv:mipsel bash
# inside the container:
cd /repo/test/research/frr-mips-build
./build-host-python.sh
./build-deps.sh
EVPN_MIPS_BUILD_MODE=blocker ./build-frr.sh   # expected failure
EVPN_MIPS_BUILD_MODE=vtysh ./build-frr.sh
```

Runtime smoke (privileged container with the retained target rootfs):

```bash
EVPN_MIPS_TARGET_ROOT=/target-rootfs \
EVPN_MIPS_INSTALL_ROOT=/mips-build/frr-rootfs \
EVPN_MIPS_DEPS_LIB_DIR=/usr/mipsel-linux-gnu/lib \
./test/research/frr-mips-runtime.sh smoke
```

The full BGP/EVPN topology, native peer configuration and GoBGP peer
configuration are recorded in
[`evidence/evpn-mips/phase-iv/configs/`](evidence/evpn-mips/phase-iv/configs/).

## 18. Evidence summary

| Claim | Evidence | Class |
|---|---|---|
| Target ABI and loader | target rootfs inspection; `elf/target-abi.txt` | `I` |
| Cross-build | build logs; scripts | `A` |
| ELF/ABI/glibc closure | `elf/*`; loader `--list`; `LD_BIND_NOW` | `A` |
| Dynamic loading | `bgpd -v`, `zebra -v`, `vtysh --help` under qemu | `A` |
| MIPS daemon startup/ZAPI | sockets, zebra client log, vtysh | `A/N6` |
| IPv6 BGP/EVPN | RIB, wire decode, withdrawal capture | `A/N6` |
| Resource/footprint | `resource/*` | `A` |
| Ownership assessment | target artifacts, source inspection, limited netns control | `I`/`A` |
| Target kernel / ER-X | not executed | `—` |
| Physical forwarding | not executed | `—` |

Detailed evidence index:
[`evidence/evpn-mips/phase-iv/README.md`](evidence/evpn-mips/phase-iv/README.md).

## 19. Post-acceptance follow-up (2026-11-29)

The follow-up is recorded in
[`frr-mips-mgmtd-followup.md`](frr-mips-mgmtd-followup.md). Corrections and
additional results that supersede the corresponding earlier statements:

* `--disable-mgmtd` in FRR 10.7.1 does not remove `mgmtd` or `libmgmt_be_nb`;
  the daemon is built unconditionally and the option only gates the test-client
  path. The accepted baseline therefore already contained `mgmtd`.
* The mgmtd/zebra SIGBUS is a demonstrated unaligned 32-bit header store at
  `lib/mgmt_msg.c:330` (`sw s6,4(v0)`, unaligned `v0`), not a build/ABI
  inconsistency. It reproduces with both baseline and coherent mgmtd builds;
  native x86 stays healthy. The full mgmtd+zebra stack remains blocked.
* The stable operational baseline remains zebra + bgpd + vtysh without a live
  mgmtd.
* The mgmtd-enabled minimal stripped deployment is 20,181,074 bytes
  (5,924,302 compressed), an 894,966-byte delta over the accepted 19,286,108
  byte minimal deployment.
* The accepted 5,988/6,384/5,924 KiB figures are guest `show memory` mallinfo
  values, not complete process memory; qemu RSS is emulator-inclusive. The
  follow-up gives explicit KiB/MiB/MB conversions and mgmtd/bgpd/zebra
  comparative values.
* `NETLINK_GENERIC` is unavailable under qemu-user; `NETLINK_ROUTE` works with
  selected `EOPNOTSUPP` messages. AF_BRIDGE/FDB and forwarding remain
  unqualified; generic-netlink failure is not evidence that FDB is blocked.
* The `update-source` IPv6 requirement is ordinary FRR peer-interface
  association, not a MIPS-specific defect. `no bgp ebgp-requires-policy` is a
  laboratory-only simplification.
* The revised Phase V gates are H0-H7 in the follow-up document. No hardware
  execution was performed.
