# Phase VII-B B5: profiling/optimization readiness, HNAT procedure and cleanup

**Date:** 2026-11-30 UTC
**Branch:** `research/mt7621-forwarding-performance`
**Base:** `main` `179df585167baddafaa2bfaae075fc6012b9fbad`; B0 `aa91a0e`;
B1 `c18e81c`; B2 `bbf7888`; B3 `b6e5a9c`; B4 `39b46f2`; B5 `ad287d9`; the
final-review commit follows.
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), EdgeOS 3.0.1, Linux
`4.14.54-UBNT`.
**Research-only.** No production configuration, route, firewall, Route64,
offload, affinity, sysctl or kernel module was changed. The global HNAT
comparison was **not executed**.

> **Final-review correction (2026-11-30).** The committed production
> verification is sanitized: production addresses/prefixes, BGP peers,
> host/WAN/tailscale/other-service addresses and the self-matching process
> line are placeholders; the config/firewall/hw_nat/memory/NAND measurements
> are retained. The host ownership/residue table is in the final review §9.
> B4-owned resources are removed, but complete host restoration is not
> claimed: the current `/tmp` reference-FRR library subtrees remain (not
> running; recursive deletion blocked by the host sandbox), and the
> pre-existing `vxlan903`/`vxlan900c`, `frr-mips-lab`/`zt` and unrelated
> `sadr-*`/`crane.txt` are documented/preserved.
> The helper scripts require `ERX_HOST`; the hard-coded management address
> was removed, and the vendor EdgeOS login banner was stripped from the text
> evidence.
> [Full final review](../../../../../../docs/research/mt7621-forwarding-performance-final-review.md).

## 1. Target profiling readiness

The target has **no** `perf`, `oprofile`, `gdb`, `strace` or `valgrind`; no
`perf_event_paranoid`, `/sys/kernel/debug`, tracing or `/proc/config.gz`.
`/proc/kallsyms` is readable as root, and Python 2.7 is present. The target
**does** have `/usr/sbin/tcpdump`, `/sbin/tc` and `/sbin/ethtool`, which
supersedes the earlier Phase VI statement that none of them existed on this
image.

Existing instrumentation is counter/queue level: `/proc/stat`,
`/proc/interrupts`, `/proc/softirqs`, `/proc/net/softnet_stat`,
`/proc/net/dev`, `ethtool -S`, `tc -s`, packet capture, FRR `show` and
`/proc/mt7621/hw_nat`. There is no function-level profiler. A cross-built
`perf`/oprofile/gdb/strace or a kernel with perf events/ftrace/kprobes and
debug symbols would be required for function-level hot paths; that is a
kernel/tooling change outside the Phase VII-B authorization and was not made.

The full inventory is in `profiling-capabilities.txt`.

## 2. Optimization ranking

`optimization-ranking.md` ranks the candidates by demonstrated bottleneck
relevance, expected benefit, work, reversibility, production impact and
measurement method:

1. `itf0` RX page pool/NAPI/softnet backlog (B2 64 B ~27k pps ceiling with
   `page_frag_alloc` drops; B4 softnet/time_squeeze).
2. RPS/IRQ affinity and per-CPU distribution (B4 CPU0/2/3 40-80%, softnet;
   Ethernet IRQ on CPU0, RPS 0xe).
3. VXLAN GSO/GRO/offload/queueing (B4 TCP 232-294 Mbps; UDP softnet bursts;
   no hardware VXLAN offload).
4. Traffic generator/receiver methodology (ER-X userspace endpoint, virtio
   VM, shared 1 GbE, ~32 kpps receiver; UDP pacing).
5. Global HNAT comparison (policy/acceleration boundary; separate procedure).
6. Function-level profiling tooling (visibility; absent).

No claim is made that GSO, checksum offload, memory bandwidth or skb copying
is the dominant bottleneck; the evidence is at the counter/per-CPU/softirq/
softnet/path level.

## 3. Global HNAT comparison

The current configuration is `set system offload hwnat enable` and
`set system offload ipsec enable`; `show ubnt offload` reports IPSec and
HWNAT loaded; `/proc/mt7621/hw_nat` is `1`; conntrack was 813/262,144 at
capture. The separate
[`hnat-global-comparison-procedure.md`](../../../../../../docs/research/hnat-global-comparison-procedure.md)
contains the exact `set system offload hwnat disable/enable` commands,
commit/save sequence, expected module behavior, production/Route64/management
effects, targeted rollback (not a blind full-config restore), post-restore
verification and the test matrix. It is **prepared, not executed**, and
requires explicit maintainer authorization for the concrete procedure.

## 4. Cleanup and production restoration

Removed (B4-owned): ER-X `vxres7`, `/root.dev/vxres-20261130`, the FRR
mgmtd/zebra/staticd/bgpd daemons, iperf3, the `/tmp` research scripts/logs;
host `p7a`/`p7b` (with `mva7`/`mvb7`, `vxe7r`, `brr7`, `tnr7`), GoBGP 3.37.0,
the reference FRR zebra/bgpd, iperf3, the B4 FRR config/run directories and
the B4 logs; the B4 `/tmp` scripts/JSONs. The raw cleanup is in
`cleanup-raw.txt`.

Preserved: production config/BGP/Route64/firewall/interfaces/management;
the 15 unrelated `sadr-*` host namespaces; the pre-existing host
`vxlan903`/`vxlan900c` links and the earlier `frr-mips-lab`/`zt` lab
processes (these predate B4 and are not B4-owned); the preserved Phase VI
`frr-mips-lab` build. The host `/tmp` reference-FRR extraction retains a
library subdirectory (root-owned; the host's recursive-deletion sandbox
refused it); it is not running and not a production resource. The committed
production-verification file is sanitized (placeholders; measurements
retained); the ownership/residue classification and the
no-complete-host-restoration qualification are in the final review §9.

Production verification (`production-verification.txt`):

| Check | Result |
|---|---|
| `/config/config.boot` | `92aaf640…c174cd`, 51,840 B |
| Normalized firewall IPv4 / IPv6 | `8a2d926…` / `a792dff…`; 157/141 `-A` rules; 35 ipsets |
| Production BGP | 2 neighbors, 1 Established, 1 Active (H0 match) |
| `hw_nat` / `show ubnt offload` | `1`; IPSec and HWNAT loaded; `set system offload hwnat enable` / `ipsec enable` |
| Research namespace/processes | no `vxres7`; runtime absent; no B4 FRR/iperf3 |
| `MemAvailable` / NAND free / `/tmp` free | 132,096 kB / 127,864 kB / 126,508 kB |
| Production interfaces/routes | switch0/eth0-4/switch0.* present; production routes unchanged |
| Conntrack | 1,176 / 262,144 (production traffic) |
| Host | `p7a`/`p7b` absent; 15 `sadr-*` preserved; no B4 gobgpd/b4ref/iperf3; `enp1s0` production |

The ER-X `vxlan900`/`vxlan41913` and the host `vxlan903`/`vxlan900c` predate
B4 and were preserved.

## 5. Final HEAD and validation

B4 `39b46f2`; B5 `ad287d9`; the final-review commit follows. Validation:
`test/run.sh` reports **ALL TESTS PASSED**; `git diff --check` is clean; the
B4 and B5 evidence checksums pass after the identity/sanitization/README
corrections; the committed Go route generator builds from
`evidence/phase7b/b4/routegen/`. The final HEAD is the final-review commit on
`research/mt7621-forwarding-performance`; no push or merge at the B5 cut.

## 6. Remaining limitations

* The global HNAT comparison was not executed; the procedure is the separate
  authorization deliverable.
* Function-level profiling is unavailable on the target without new tooling
  or kernel configuration; no such change was made.
* The host retains pre-existing lab resources (`vxlan903`/`vxlan900c`,
  `frr-mips-lab`/`zt` processes), the current `/tmp` reference-FRR library
  residue and unrelated `sadr-*`/`crane.txt`; the B4-owned resources are
  removed, but complete host restoration is not claimed. The ownership/
  residue table is in the final review §9.
* The B4 measurement limitations remain as recorded in the B4 README:
  single runs, two VTEPs only, UDP pacing/endpoint limits, host virtio/1 GbE,
  and no clean 64 B ceiling.
