# Physical EdgeRouter X IPv6 EVPN qualification

**Status:** Phase V research complete, 2026-11-29.
**Base:** `4656e29c3bc91be4edb85183277f61660b428d35` (PR #16 merge).
**Branch:** `research/physical-erx-evpn`.
**Target:** EdgeRouter X (`ER-e50`), EdgeOS 3.0.1 build 5862409, Linux `4.14.54-UBNT`,
MIPS 1004Kc, 253,192 kB RAM, 220,080 kB NAND.
**FRR:** 10.7.1, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` (the accepted Phase IV MIPS
build, no FRR source patch).
**Reference:** FRR 10.7.1 in the pinned `evpn-frr-lab:10.7.1` x86_64 image, in a dedicated
dev-host network namespace.
**Evidence classes:** **H** physical ER-X hardware, **N** general Linux namespace, **A** automated
off-device, **I** source. **Qualification level:** A (IPv6 dataplane over dual-stack
infrastructure, with IPv4 management connectivity/SSH); this is not Level C or D.
**Scope:** one physical ER-X, one Linux reference VTEP on a separate host, one L2VNI (VNI 5001).
Both VTEPs run FRR 10.7.1; the reference is a separate FRR instance/host, not an independent EVPN
protocol implementation.
**Privacy:** the production LAN `/64`, Route64 endpoint/prefixes, the device serial and interface
MACs, and production BGP peer addresses are withheld. Experimental underlay addresses are written
`PREFIX::5e01` / `PREFIX::5e02`; tenant addresses use `2001:db8:50::/64`. Raw production
configuration, routing tables, firewall rules, private keys and packet captures are not committed.

## 1. Result

The physical ER-X ran native MIPS FRR 10.7.1 and established an IPv6 BGP L2VPN EVPN session with a
separate dev-host Linux reference running FRR 10.7.1. Both VTEPs use the same FRR implementation;
the reference is not an independent EVPN protocol implementation. The experiment covers one
physical ER-X, one reference VTEP and one L2VNI (VNI 5001). Both sides originated and received:

* EVPN type 3 (IMET) routes with IPv6 Originating Router IP, RD, ET:8 and RT `65010:5001`;
* EVPN type 2 MAC-only routes;
* EVPN type 2 MAC/IP routes with the tenant IPv6 address.

The ER-X's zebra programmed the vendor 4.14.54-UBNT kernel with the remote VTEP flood entry, the
remote tenant MAC (self and bridge-master FDB), and the remote-MAC entries were withdrawn and
reinstalled after a BGP session interruption. Tenant IPv6 ND, known unicast, ARP broadcast/unknown
unicast, IPv4 broadcast, IPv6 multicast, TCP and UDP all crossed a traditional VXLAN VNI 5001 over
an IPv6 outer underlay. The complete causal chain was observed:

```text
local MAC learning -> EVPN type 2/3 advertisement -> remote import
-> zebra FDB programming -> IPv6 VXLAN packet -> application delivery
```

**The core daemons are not stable unbounded on this target.** The accepted Phase IV
`--disable-mgmtd` build enters a persistent northbound operational-data notification loop against
a closed mgmtd backend immediately at startup. The measured loop produced 28,364 `NB_OP_CHANGE` and
14,181 `BE-client` errors in 173 s, a 6.5 MB log, and ~13% CPU; a later bounded run produced
25.5 MB of log in ~11 minutes at ~38 KB/s. This is a target-specific management-build limitation,
not a forwarding failure. The physical EVPN experiment therefore used bounded windows (24–32 MB
tmpfs logs, 120/600 s independent watchdogs, and 192 MB per-daemon virtual-memory caps—containment
per daemon, not an aggregate memory budget for the 253 MB RAM device) and stopped at the
log-growth threshold. The no-MGMTd configuration is explicitly unsuitable for unbounded operation
and must not be deployed as a stable service until the MGMTd/northbound defect is corrected.

Not claimed:

* a stable production daemon configuration or a production deployment;
* mgmtd operation (the coherent mgmtd+zebra stack remains blocked by the explicit
  `mgmt_msg_hdr` alignment SIGBUS);
* VXLAN/bridge interface creation by FRR (the interfaces were created as experimental scaffolding;
  zebra programmed the remote and flood FDB state);
* product package, installer, template or reconciler integration;
* IPv6-only management (Level C) or IPv6-only CI/dependency acquisition (Level D);
* saturation throughput or long-duration stability.

## 2. Scope, authorization and safety

The maintainer authorized physical access to the ER-X, read-only discovery, an off-device
configuration backup, temporary staged FRR execution, isolated experimental namespaces and
interfaces, bounded BGP/EVPN and FDB experiments, controlled tenant traffic, packet capture of
experimental traffic, and exact cleanup. The experiment did **not**:

* change production routing, firewall, policy routing, physical interface ownership or the Route64
  VXLAN;
* install a package, replace a system library/loader, replace an EdgeOS daemon, install a startup
  service or alter a configuration template;
* reboot, factory-reset, unload a kernel module, patch FRR or run saturation traffic;
* use live credentials or production configuration as test fixtures.

The isolated path used a macvlan on the production LAN VLAN interface. The macvlan was moved
into the research network namespace; the default namespace never had an address on it. No
default-namespace route or firewall exception was added. Tenant traffic was encapsulated to the
experimental VTEP only (VNI 5001, `2001:db8:50::/64`). The production state was backed up and
verified before the experiment and re-verified after cleanup.

The coexistence with the EdgeOS stack was temporary and namespace-scoped; it is not a long-term
production coexistence design, service lifecycle or stability claim. The reference container and
research namespace were removed; no persistent service, package or configuration change was made.

## 3. Hardware and repository baseline (H0)

| Item | Value |
|---|---|
| Platform | EdgeRouter X, `ER-e50`; MediaTek MT7621 / MIPS 1004Kc V2.15 |
| Firmware | EdgeOS 3.0.1, build 5862409 (2025-09-24), single running/default image |
| Kernel | Linux `4.14.54-UBNT` `#1 SMP`, MIPS32r2, 2 CPUs |
| RAM | 253,192 kB total; 110,232 kB `MemAvailable`; no swap |
| NAND | 220,080 kB, 127,336 kB free before staging |
| `/tmp` | 126,596 kB tmpfs (memory-backed) |
| Load / CPU | 1.50 / 1.45 / 1.46; ~16.8% busy over 10 s (user 6.5%, sys 2.4%, softirq 7.8%) |
| Memory detail | `Slab` 37,236 kB; `SUnreclaim` 18,128 kB; `Shmem` 4,360 kB; no OOM; 0 kernel error lines |
| Loader / libc | `/lib/ld.so.1` SHA-256 `32dc3b34…`; `libc-2.24.so` SHA-256 `c26dc6ea…`; glibc 2.24-11+deb9u4 |
| Modules | `vxlan.ko` `7c346342…`; `bridge.ko` `526f9ebe…`; `veth.ko` `ff3c5626…`; `vxlan`, `bridge`, `8021q` loaded |
| Production config | `/config/config.boot` SHA-256 `92aaf640142ec42bf39f5debb57350b3bd75091d47f471c0ceedc4c8b6c174cd`, 51,840 bytes |
| Production routing | One Established IPv6 BGP session (peer/prefix withheld); the production Route64 VXLAN and IPv6 policy table/rules preserved (details withheld) |
| Production daemons | EdgeOS `imi`, `nsm`, `ribd` and the Quagga-family `bgpd`/`ospfd`/`ospf6d`/`ripd`/`ripngd`; no upstream Zebra |
| Production firewall | iptables/ip6tables rule sets and 35 ipsets; raw rules and counters not committed |
| Recovery | Existing key-based SSH, `sudo`, serial console, prior `restore-runtime.sh`, maintainer backup router; no reset/reboot used |

The raw baseline includes production addresses and is retained privately off-device. The
sanitized extract is in [`evidence/evpn-physical-erx/baseline.txt`](evidence/evpn-physical-erx/baseline.txt).

## 4. Recovery and configuration backup

Before any experimental object was created:

1. `/config/config.boot` was copied off-device in binary form.
2. The local copy and the on-device file produced the same SHA-256
   (`92aaf640…c174cd`) and size (51,840 bytes).
3. The existing recovery/runtime-restore material and the current production routing, policy
   routing, interfaces, VXLANs, firewall and BGP state were captured privately.
4. The maintainer had local recovery access, a backup router and the firmware recovery procedure
   available. A factory reset was not executed and was not assumed to recover every failure.

## 5. Native deployment, ABI and loader execution (H1/H1b)

The accepted Phase IV stripped deployment was reused unchanged:

| Item | Identity |
|---|---|
| Archive | `minimal-stripped.tar.gz` SHA-256 `47da51f40abd9c623ae671905c869cac9fd677bf03be36691400c66d37c33a0a`, 5,673,121 bytes |
| Contents | 60 files, 15 symlinks, 91 tar entries |
| `bgpd` build ID | `9a47bcb0a9dac807fadabcce4698474e3519e455` |
| `zebra` build ID | `02682bfe8f5e987d3ccfba120d4b642678634265` |
| ELF | ELF32 LSB MIPS R3000, flags `0x70001007` (`noreorder, pic, cpic, o32, mips32r2`), hard-float FPXX |
| Interpreter | `/lib/ld.so.1` |
| Staging | `/root.dev/vxres-20261129/root` (NAND-backed, not `/tmp`), 13.7 MB |

Every one of the 60 file hashes verified on-device (60 OK, 0 failed); all 15 symlink targets
matched. Native execution through the target loader/libc produced `bgpd version 10.7.1` and
`zebra version 10.7.1`; `vtysh` executed and parsed options. The loader resolved staged
`libfrr`/`libyang`/`libjson-c`/`libatomic`/`libpcre2`/`libc` and the target system
`libm`/`librt`/`libpthread`/`libcrypt`/`libdl`. `zebra -C` parsed the config and exited 0.

The chroot runtime needed the target `libnss_files` module (for `privs_init` to resolve `root`)
and the target glibc `libm`/`libpthread`/`libdl`/`librt`/`libcrypt` counterparts. The target's
`log file` config command was rejected by this build; `--log file:` was used instead. `bgpd -C`
passed 23 of 24 runs; the one failure was a `bgp_keepalives_off(): assertion (fpt->running)`
SIGABRT in a dry-run, not reproduced in 20 subsequent MIPS runs or 20 native x86 runs, and not
observed during daemon operation. The ELF/loader result is native target execution; it is not a
forwarding claim.

Details: [`deployment.txt`](evidence/evpn-physical-erx/deployment.txt).

## 6. Namespace, underlay and isolation (H2)

The target kernel supports the required primitives at runtime:

| Primitive | Result |
|---|---|
| `ip netns` add/exec | PASS |
| veth pair creation and cross-namespace move | PASS |
| Linux bridge and bridge ports | PASS |
| Traditional VXLAN in a non-default namespace | PASS |
| IPv6 in a non-default namespace | PASS |
| AF_BRIDGE FDB dump/add/delete | PASS (per-device dump; all-device dump EINVAL) |
| macvlan on the production LAN VLAN moved to a namespace | PASS; not visible in the default namespace |

A two-namespace test used an IPv6-only veth underlay (`2001:db8:5::/64`), VNI 5001, bridges and
tenant veth endpoints. The underlay ping passed 3/3; tenant IPv6 passed 5/5 and 3/3; tenant IPv4
passed 5/5, all with 0% loss for those namespace tests. The VXLAN auto-MTU was 1430 (1500-byte underlay minus 70 bytes of
IPv6 VXLAN overhead). Remote MACs were learned on the VXLAN ports and the all-zero flood entry was
present.

The AF_BRIDGE probe sent `RTM_NEWNEIGH` with `NTF_MASTER|NTF_SELF|NTF_EXT_LEARNED`,
`NUD_REACHABLE`, `NDA_LLADDR`, `NDA_MASTER`, `NDA_VNI` and an IPv6 `NDA_DST`; the request was
accepted, the fake MAC `02:00:00:00:05:01` appeared in both the VXLAN self FDB and the bridge
master FDB (`brctl showmacs`, port 2), and `RTM_DELNEIGH` removed it. The all-device AF_BRIDGE dump
returns EINVAL on this target; `ip -f bridge neigh show dev <dev>` works. `ip -f bridge neigh del`
rejects MAC syntax; the netlink delete was used. The target has no `tcpdump`, `tc`, `ethtool` or
`strace`; Python 2.7 AF_NETLINK/AF_PACKET are available.

The experimental macvlan on the production LAN VLAN interface received `PREFIX::5e01/64`; the dev
host's reference interface received `PREFIX::5e02/64`. Bidirectional IPv6 ping was 4/4 in each
direction. No default-namespace route, firewall rule or interface address was changed.

Details: [`h2-capabilities.txt`](evidence/evpn-physical-erx/h2-capabilities.txt).

## 7. Daemon operation and the no-MGMTd northbound loop (H3)

Native zebra, bgpd and vtysh ran inside the chroot/netns:

* vtysh `show version`: FRRouting 10.7.1 on Linux `4.14.54-UBNT`, exit 0;
* `show interface brief`: `bre5`, `lo`, `mv5`, `sit0`, `tne5`, `tne5-p`, `vxe5`;
* `show zebra`: EVPN On, 14 route installs;
* `show evpn vni`: VNI 5001 L2 on `vxe5`, bridge `bre5`;
* `show bgp l2vpn evpn`: local type 3 `[3]:[0]:[128]:[PREFIX::5e01]`, RD `10.0.0.5:2`,
  ET:8, RT `65010:5001`;
* ZAPI worked (bgpd received interface and VNI state from zebra).

Measured at startup/idle: zebra RSS 7,964 kB, PSS 7,360 kB, 7 threads, 47 fds, ~13.5% CPU;
bgpd RSS 9,760 kB, PSS 8,792 kB, 4 threads, 24 fds, ~0.8% CPU. These are no-MGMTd measurements;
they are not a complete MGMTd-enabled resource qualification.

**No-MGMTd loop.** At startup zebra immediately entered a northbound operational-data notification
loop against a closed mgmtd backend. The first log lines were:

```text
BE-client: msg_conn_send_msg: can't send message on closed connection
NB_OP_CHANGE: oper_walk_done: ERROR: Error sending notification message for path:
  /frr-interface:lib/interface[name="bre5"]/state
NB_OP_CHANGE: oper_walk_done: ERROR: Error notifying for datastore path:
  /frr-interface:lib/interface[name="bre5"]/state: generic error
```

In the first unbounded observation: 28,364 `NB_OP_CHANGE` and 14,181 `BE-client` errors in 173 s,
a 6.5 MB log, and ~12.8% CPU. A 12 s sample produced 2,032/1,015 errors; the loop writes at
~38 KB/s. A 25.5 MB tmpfs log accumulated in ~11 minutes. The daemons remained vtysh/ZAPI
responsive and handled TERM cleanly (`Terminating on signal`, `Zebra final shutdown`, bridge
cleanup; bgpd EVPN route uninstall/VRF deletion), but the configuration is explicitly unsuitable
for unbounded operation. The bounded runs used 24–32 MB tmpfs logs, 120/600 s independent
watchdogs, and a 192 MB per-daemon virtual-memory cap. The cap is containment per daemon, not an
aggregate budget for the 253 MB/256 MB device: two daemons could each reach 192 MB virtual, and the
measured RSS/PSS—not the cap—are the resource evidence. The watchdog did not fire.

Netlink/startup observations on the target: `NETLINK_ROUTE` works; membership in
`RTNLGRP_TUNNEL` and `RTNLGRP_BRVLAN` returns EINVAL (non-fatal); the 4.14 vendor kernel has no
ethtool `NETLINK_GENERIC` family (one fallback log); the MPLS path is disabled. The QEMU-specific
`EOPNOTSUPP` and overrun signatures did **not** appear: 0 `EOPNOTSUPP`, 0 `overrun`; AF_BRIDGE
appeared 25–44 times and RTM_ messages 66 times in the sampled logs. The `ip -d link` VXLAN
attribute decode on this iproute2 is unreliable (garbage numeric fields); `ip link` and
`ip -f bridge neigh show dev` are the usable views.

Details: [`h3-daemons.txt`](evidence/evpn-physical-erx/h3-daemons.txt).

## 8. IPv6 BGP EVPN (H4)

| Item | ER-X | Reference |
|---|---|---|
| AS / router ID | 65010 / 10.0.0.5 | 65010 / 10.0.0.6 |
| Transport | `PREFIX::5e01` | `PREFIX::5e02` |
| Address families | IPv6 EVPN (iBGP) | IPv6 EVPN (iBGP) |
| State | Established | Established |
| Prefixes | 6 (local type 2 MAC-only, type 2 MAC/IP, type 3; remote type 2 MAC-only, type 2 MAC/IP, type 3) | 6 |

The local RD is `10.0.0.5:2`; the remote RD is `10.0.0.6:2`; both use RT `65010:5001`, ET:8 and
IPv6 VTEP next hops. The type 3 PMSI tunnel type was 6 (ingress replication). The MAC/IP NLRIs
were:

```text
[2]:[0]:[48]:[86:d8:cc:5d:07:6f]:[128]:[2001:db8:50::1]   (ER-X tenant)
[2]:[0]:[48]:[da:69:50:1d:88:e4]:[128]:[2001:db8:50::2]   (reference tenant)
```

Origination and reception are recorded separately:

| Side | Originated | Received/imported |
|---|---|---|
| ER-X | type 2 MAC-only `86:d8:cc:5d:07:6f`; type 2 MAC/IP `[2]:[0]:[48]:[86:d8:cc:5d:07:6f]:[128]:[2001:db8:50::1]`; type 3 `PREFIX::5e01` | reference type 2 MAC-only `da:69:50:1d:88:e4`; type 2 MAC/IP `[2]:[0]:[48]:[da:69:50:1d:88:e4]:[128]:[2001:db8:50::2]`; type 3 `PREFIX::5e02` |
| Reference | type 2 MAC-only `da:69:50:1d:88:e4`; type 2 MAC/IP `[2]:[0]:[48]:[da:69:50:1d:88:e4]:[128]:[2001:db8:50::2]`; type 3 `PREFIX::5e02` | ER-X type 2 MAC-only `86:d8:cc:5d:07:6f`; type 2 MAC/IP `[2]:[0]:[48]:[86:d8:cc:5d:07:6f]:[128]:[2001:db8:50::1]`; type 3 `PREFIX::5e01` |

Both VTEPs implement FRR 10.7.1; the reference is a separate host/instance, not an independent EVPN
protocol implementation. This is not cross-implementation evidence; the Phase III FRR/GoBGP work
covers that separately.

To create the local MAC/IP association without manually touching remote FDB entries, each tenant
bridge received a diagnostic SVI address (`2001:db8:50::fe/64` on `bre5`,
`2001:db8:50::ff/64` on `brr5`) and a static neighbor entry pointing at its local tenant MAC. This
is an explicitly identified control-plane diagnostic input, not an EVPN FDB entry. The local
MAC/IP origination on each side is recorded separately in the table above; the other side's route
is reception/import.

Withdrawal/recovery: stopping the reference bgpd moved the ER-X neighbor to Active, removed the
three remote prefixes (6→3 local), removed the remote VTEP, and removed the remote/all-zero FDB
entries. Restarting the reference bgpd restored the session, all 6 prefixes, the remote VTEP, the
`extern_learn` remote MAC and the flood entries; the specific 3-packet ICMPv6 test recovered 3/3
(0% loss for that test).

Real EVPN UPDATE messages are retained in the reference bgpd debug log, including send/receive
records for MAC-only, MAC/IP and type 3 NLRI and End-of-RIB; examples:

```text
send UPDATE RD 10.0.0.6:2 [2]:[0]:[48]:[da:69:50:1d:88:e4]:[128]:[2001:db8:50::2] label 5001 l2vpn evpn
rcvd RD 10.0.0.5:2 [2]:[0]:[48]:[86:d8:cc:5d:07:6f]:[128]:[2001:db8:50::1] label 5001 l2vpn evpn
send UPDATE RD 10.0.0.6:2 [3]:[0]:[128]:[PREFIX::5e02] label 5001 l2vpn evpn
```

The reference-side pcap captured the TCP FIN/SYN/RST session interruption and VXLAN router
solicitation frames; the UPDATE payload window was not captured at the packet level. The daemon
update log is the retained real-message record.

**Capture locations and limitations.**

* Reference VTEP: tcpdump inside the reference namespace on its production-LAN VLAN macvlan
  captured the tenant VXLAN outer/inner packets and the BGP TCP FIN/SYN/RST; it did not capture
  the BGP UPDATE payload window.
* ER-X: no tcpdump/strace; the AF_PACKET probe on `mv5` returned 0 (the macvlan does not expose
  the outer VXLAN frames). ER-X `vxe5`/`mv5` counters and FDB state were used instead; no
  ER-X-side packet capture exists.
* BGP UPDATE contents are from the reference bgpd `debug bgp updates` log, not a wire pcap. Raw
  packet captures are not committed.

Details: [`h4-evpn.txt`](evidence/evpn-physical-erx/h4-evpn.txt).

## 9. Vendor-kernel FDB and netlink programming (H5)

The ER-X zebra programmed the vendor kernel with:

| State | ER-X target kernel view | Reference view |
|---|---|---|
| Remote tenant MAC `da:69:50:1d:88:e4` | `ip -f bridge neigh show dev vxe5`: `REACHABLE` plus external-learn entry; `brctl showmacs bre5` port 2 (`vxe5`) | `86:d8:… dst PREFIX::5e01 self extern_learn` |
| All-zero flood | `??? 00:00:00:00:00:00 NOARP,PERMANENT` | `00:00:00:00:00:00 dst PREFIX::5e01 self permanent` |
| Bridge master entry | `brctl showmacs` remote MAC on `vxe5`; `show evpn mac` remote VTEP | `86:d8:… vlan 1 extern_learn master brr5` |
| Local tenant MAC | `show evpn mac`: `86:d8:…` on `tne5`, neighbor `2001:db8:50::1 Active` | local tenant `da:69:…` on `tnr5`, neighbor `2001:db8:50::2 Active` |

The ER-X zebra log shows the decoded FRR-generated requests and kernel notifications:

```text
Rx RTM_NEWNEIGH AF_BRIDGE IF 6 st 0x2 fl 0x0 MAC 86:d8:cc:5d:07:6f          (local learn)
Tx RTM_NEWNEIGH family ipv6 IF bre5 Neigh 2001:db8:50::2 MAC da:69:… flags 0x10 state 0x40
Tx RTM_NEWNEIGH family bridge IF vxe5 MAC da:69:… dst PREFIX::5e02 nhg 0 rem
Tx RTM_NEWNEIGH family bridge IF vxe5 VNI 5001 MAC 00:00:… VTEP PREFIX::5e02 vid 10
Tx RTM_DELNEIGH family bridge IF vxe5 MAC da:69:… dst PREFIX::5e02 nhg 0 rem
Tx RTM_DELNEIGH family bridge IF vxe5 VNI 5001 MAC 00:00:… VTEP PREFIX::5e02 vid 10
```

The target accepted the FRR-compatible subset:

* `NDA_VNI` / `NDA_SRC_VNI` / VTEP: decoded VNI 5001 and VTEP in the flood request; the flood entry
  installed;
* `NDA_MASTER`: the master/bridge entry is present (reference `master brr5`; ER-X bridge remote MAC
  on `vxe5`);
* `NTF_SELF` / `NTF_MASTER` / `NTF_EXT_LEARNED`: decoded `fl 0x2/0x10/0x12` and reference
  `self`/`master`/`extern_learn`; `flags 0x10` on the neighbor install;
* `NLM_F_APPEND` / `NLM_F_REPLACE`: used by FRR for the flood and remote-MAC paths; the resulting
  flood and remote entries are installed; the FRR decoder does not print the raw flag names;
* `NDA_PROTOCOL`, `NDA_FDB_EXT_ATTRS`, `NDA_EXT_FLAGS`, `NDA_NH_ID`: not defined/applicable in the
  4.14 UAPI; they did not block installation.

One non-fatal `netlink-dp` error `No such file or directory, type=RTM_DELNEIGH` occurred during the
reference VTEP withdrawal/re-add; the following `RTM_NEWNEIGH` restored the flood entry and
forwarding stayed correct. No remote FDB entry was manually populated. The target lacks `strace`
and tcpdump, and the FRR decoder prints decoded fields rather than raw `NDA_*`/`NLM_F_*` bytes;
the installed kernel state, the decoded requests and the reference `bridge fdb` view are the
evidence. The source-derived compatibility table in
[`evpn-kernel-capabilities.md`](evpn-kernel-capabilities.md) remains the attribute-level reference.

Details: [`h5-fdb.txt`](evidence/evpn-physical-erx/h5-fdb.txt).

## 10. Physical IPv6 VXLAN forwarding (H5b)

The reference-side tcpdump inside the reference namespace on its production-LAN VLAN macvlan captured the tenant VXLAN tests as:

```text
IPv6 PREFIX::5e01 -> PREFIX::5e02, UDP 4789, VXLAN VNI 5001,
  inner IPv6 2001:db8:50::1 -> 2001:db8:50::2 (ICMPv6 echo request)
IPv6 PREFIX::5e02 -> PREFIX::5e01, UDP 4789, VXLAN VNI 5001,
  inner IPv6 2001:db8:50::2 -> 2001:db8:50::1 (ICMPv6 echo reply)
```

| Class | Result |
|---|---|
| IPv6 Neighbor Discovery | NS/NA over VXLAN (tenant ping, multicast test) |
| Known unicast | tenant IPv6 ping 5/5 and 3/3, 0% loss; TCP HTTP GET/200 `physical-erx-vxlan`; UDP echo `hello-udp` |
| Unknown unicast | ARP who-has 192.0.2.99 flooded over VXLAN; no reply (expected) |
| Broadcast | ICMP 192.0.2.1 -> 192.0.2.255 over VXLAN; no reply (expected) |
| IPv6 multicast | `ff02::1` all-nodes 2/2, 0% loss, +3 duplicates; replies from ER-X and reference tenants/bridges |
| TCP | HTTP GET and HTTP/1.0 200 over VXLAN, inner TCP 8080 |
| UDP | inner UDP 9999 echo, `hello-udp` |

The zero-loss figures are scoped to the specific tested flows above: the 5/5 and 3/3 ICMPv6
pings, one TCP HTTP GET/200, one UDP echo, the multicast probe, and the broadcast/ARP probes (which
correctly had no replies). They are not a loss-under-load, throughput or long-duration claim.

ER-X counters at the end of the bounded run: `vxe5` 58 RX/51 TX, 0 errors, 15 TX drops; `mv5`
720 RX/145 TX, 0 errors, 568 multicast. The 15 TX drops are an aggregate `vxe5` counter; they were
not attributed to the tested flows and were not investigated further, so their relationship to
application delivery is unknown. The tested flows still passed. The AF_PACKET probe on `mv5`
returned 0 packets despite the successful pings; the EdgeOS production LAN VLAN macvlan does not
expose the VXLAN outer frames to AF_PACKET in the namespace. The reference capture plus ER-X
counters/FDB are the physical evidence; no ER-X-side packet capture exists, and raw pcaps are not
committed. Production networks did not receive tenant traffic: all tenant frames were encapsulated
to VNI 5001 between the experimental VTEP addresses.

Details: [`h5b-forwarding.txt`](evidence/evpn-physical-erx/h5b-forwarding.txt).

## 11. Resource characterization and stop thresholds (H6)

| Point | ER-X RSS / PSS | Threads / fds | CPU | System |
|---|---|---|---|---|
| EdgeOS idle (H0) | — | — | ~16.8% busy | MemAvailable 110,232 kB; NAND 124.4 MB free; load 1.50 |
| FRR startup/idle (H3) | zebra 7,964 / 7,360 kB; bgpd 9,760 / 8,792 kB | 7/47; 4/24 | ~13.5% / 0.8% | NAND 116,768 kB free after 13.7 MB staging |
| BGP + one VNI + 6 prefixes + traffic (H6) | zebra 7,876 / 7,002 kB; bgpd 9,512 / 8,750 kB | 7/47; 4/25 | 12.0% / 0.3% | MemAvailable 71,344 kB; Shmem 29,508 kB (25.5 MB log); Slab 30,200 kB; SUnreclaim 19,132 kB; NAND 117,968 kB free; load 1.73; no OOM |

The zebra loop dominates CPU and log growth (~38 KB/s; 12–14% of one core). The run reached the
24 MB log-growth stop threshold (25.5 MB observed; 32 MB tmpfs cap), so it was stopped. Other
stop thresholds were not reached: `MemAvailable` < 40 MB, NAND < 50 MB, CPU > 50% sustained, OOM,
kernel error, daemon exit, production BGP/forwarding change, management loss. No route churn,
saturation benchmark or long-duration test was performed. The measured RSS/PSS are native MIPS
values, not qemu-emulator values, and are for the no-MGMTd build only. They are not a complete
MGMTd-enabled resource qualification: the mgmtd-enabled build has a larger footprint (Phase IV:
20,181,074 bytes vs 19,286,108 bytes minimal stripped; mgmtd/staticd/libmgmt_be_nb) and cannot be
resource-qualified until the alignment fault is fixed. The 192 MB per-daemon cap is a containment
limit, not an aggregate memory budget for the 253 MB/256 MB device; the measured RSS/PSS are the
resource evidence.

Details: [`h6-resources.txt`](evidence/evpn-physical-erx/h6-resources.txt).

## 12. MGMTd disposition

The Phase IV mgmtd finding is unchanged: FRR 10.7.1 builds mgmtd unconditionally; the coherent
mgmtd+zebra stack raises SIGBUS on strict-alignment MIPS in `lib/mgmt_msg.c:330`
(`mhdr->len = mlen`) because the header is appended at an unaligned stream offset. The smallest
correction remains a local `struct mgmt_msg_hdr` plus `memcpy()` (or byte-wise stores), with an
architecture-independent regression test.

This experiment did not patch FRR and did not start the known-faulting mgmtd+zebra combination on
the router. It did establish the complementary target result: the accepted `--disable-mgmtd`
baseline loops on the northbound notification path against a missing mgmtd backend and is
explicitly unsuitable for unbounded operation. The unaligned `mgmt_msg_hdr` store is an explicit
engineering blocker; no FRR patch was applied and the mgmtd-enabled stack remains unqualified. The
next engineering assignment is therefore the alignment fix plus a runtime-qualified mgmtd build:
start mgmtd, start zebra against it, verify no SIGBUS, verify the northbound loop is gone, measure
RSS/CPU/log growth, and only then consider a stable management configuration. Until then, no-MGMTd
daemon operation is limited to bounded research windows.

## 13. Target-specific limitations

1. **No-MGMTd northbound loop** (explicit blocker for unbounded operation): persistent NB/BE
   errors, ~12–14% CPU, ~38 KB/s log. The configuration is explicitly unsuitable for unbounded
   operation; bounded research runs only.
2. **MGMTd SIGBUS** is an explicit engineering blocker; no FRR patch was applied; the
   mgmtd-enabled resource qualification is incomplete.
3. `RTNLGRP_TUNNEL` (34) and `RTNLGRP_BRVLAN` membership return EINVAL; non-fatal.
4. The 4.14 vendor kernel has no ethtool `NETLINK_GENERIC` family; one fallback log. No
   `EOPNOTSUPP`/overrun target signature.
5. The all-device AF_BRIDGE dump returns EINVAL; use per-device dumps.
6. `ip -f bridge neigh del` rejects MAC syntax; use netlink delete.
7. `ip -d link` VXLAN attribute decode is unreliable; use `ip link`/`ip -f bridge`.
8. No `tcpdump`, `tc`, `ethtool`, `strace` or `timeout` on the target; Python 2.7
   AF_NETLINK/AF_PACKET are available.
9. AF_PACKET on the production LAN VLAN macvlan captures 0 outer VXLAN frames; use reference-side capture
   and ER-X counters/FDB.
10. One non-fatal `RTM_DELNEIGH` ENOENT during the reference VTEP re-add; final state correct.
11. 15 TX drops on `vxe5` are an aggregate counter; they were not attributed to the tested flows
    and were not investigated further, so their relationship to application delivery is unknown.
    The tested flows passed.
12. VXLAN/bridge scaffolding was manual; FRR programmed the remote/flood FDB, not the interfaces.
13. MAC/IP origination used a diagnostic SVI/static-neighbor control; the remote FDB was not
    manually populated.
14. The production underlay was the LAN VLAN; the experimental VNI/addresses were unique, but the
    outer VXLAN packets used the production L2 segment. No production route/firewall change was
    made.
15. One physical ER-X, one reference FRR instance/host and one L2VNI; no mobility/route-churn/
    saturation. Both VTEPs are FRR 10.7.1; this is not a cross-implementation result. These are
    future work.

## 14. Cleanup and production restoration (H7)

After the bounded run:

* zebra/bgpd stopped; the 600 s watchdog killed; the 32 MB tmpfs log and proc mounts unmounted;
* `vxres5` namespace deleted (removing `mv5`, `vxe5`, `bre5`, `tne5`);
* `/root.dev/vxres-20261129` staging and all `/tmp` research files removed;
* reference container removed; the dev-host `mvr5` interface absent; `enp1s0` unchanged;
* unrelated `sadr-*` development namespaces and `crane.txt` preserved.

The coexistence was temporary and namespace-scoped; it is not a long-term production coexistence
design or a stability claim. The reference container and research namespace were removed; no
persistent service, package or configuration change was made.

Production verification:

| Check | Result |
|---|---|
| `/config/config.boot` | SHA-256 `92aaf640…c174cd`, 51,840 bytes, identical to H0 |
| Network namespaces | none |
| Production links/addresses | the production LAN VLAN interface, Route64 VXLAN and pre-existing interfaces unchanged |
| IPv6 policy | production policy table/rules unchanged (details withheld) |
| Production BGP | one Established session, as at H0 |
| Firewall | 203 IPv4 + 178 IPv6 rules byte-equivalent after stripping counters; 35 ipsets |
| NAND | 127,748 kB free (H0 127,336 kB) |
| Memory / load | MemAvailable 108,068 kB; `/tmp` 126,576 kB free; load 1.43 |
| Processes | only the production EdgeOS bgpd remains |
| Kernel log | 0 OOM/call-trace/alignment/watchdog error lines |
| Leftovers | no staging or `/tmp` research files |

Details: [`h7-cleanup.txt`](evidence/evpn-physical-erx/h7-cleanup.txt).

## 15. Recommended next assignment

1. **Fix and qualify MGMTd** (primary): apply the `mgmt_msg_hdr` alignment correction in a
   dedicated branch, add an architecture-independent regression test, build for
   `mipsel`/EdgeOS 3.0.1, run mgmtd+zebra on the target, verify the northbound loop and SIGBUS are
   gone, and measure RSS/CPU/log growth. Do not deploy mgmtd/no-mgmtd as a stable service before
   this.
2. **Stabilize the daemon configuration**: bounded-run controls, namespace lifecycle, watchdog,
   log caps and an ownership/single-writer policy for VXLAN/bridge/FDB state.
3. **Extend the physical fabric**: a second reference VTEP, type 2 mobility, withdrawal/re-add
   under traffic, route churn and convergence measurement on the ER-X.
4. **Complete the forwarding matrix**: repeat the TCP/UDP/ND/multicast/broadcast tests with
   ER-X-side capture once a target capture mechanism is available (or use the reference-side
   capture plus counters as here).
5. **Production integration and product qualification** remain separate, maintainer-authorized
   work; this result is research evidence, not a product or release qualification.

## 16. Evidence, repository state and deliverable map

**Evidence index:** [`evidence/evpn-physical-erx/`](evidence/evpn-physical-erx/README.md)
(`baseline.txt`, `deployment.txt`, `h2-capabilities.txt`, `h3-daemons.txt`, `h4-evpn.txt`,
`h5-fdb.txt`, `h5b-forwarding.txt`, `h6-resources.txt`, `h7-cleanup.txt`, `SHA256SUMS`).

**Repository state:** base `4656e29c3bc91be4edb85183277f61660b428d35`; branch
`research/physical-erx-evpn`; local commits only, no push, merge or release. The final HEAD and
working-tree status are reported with the delivery. `crane.txt` and unrelated `sadr-*`
development remain untouched; the raw production backup and raw evidence are private off-repo.

| Deliverable | Where |
|---|---|
| 1. Repository and hardware baseline | §3, `baseline.txt` |
| 2. Recovery and config backup | §4, `baseline.txt` |
| 3. Target ABI/resource measurements | §3, §5 |
| 4. Native deployment/binary identities | §5, `deployment.txt` |
| 5. Loader/daemon execution | §5 |
| 6. Namespace capability/isolation | §6, `h2-capabilities.txt` |
| 7. Native ZAPI communication | §7, `h3-daemons.txt` |
| 8. IPv6 BGP session | §8, `h4-evpn.txt` |
| 9. Physical EVPN route processing | §8 |
| 10. Vendor-kernel netlink/FDB | §9, `h5-fdb.txt` |
| 11. IPv6 VXLAN forwarding | §10, `h5b-forwarding.txt` |
| 12. Dynamic convergence | §8 (withdrawal/recovery) |
| 13. Memory/CPU measurements | §11, `h6-resources.txt` |
| 14. MGMTd disposition | §12 |
| 15. Target-specific limitations | §13 |
| 16. Cleanup/production verification | §14, `h7-cleanup.txt` |
| 17. Recommended next assignment | §15 |
| 18. Base/branch/HEAD/status | §16 and delivery |
