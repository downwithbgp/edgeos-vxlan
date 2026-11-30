# B5 target profiling and optimization readiness

**Date:** 2026-11-30 UTC. Read-only; no kernel, driver, IRQ, RPS, XPS or sysctl
change.

## 1. Target profiling capability

| Item | Result |
|---|---|
| `perf` | missing |
| `oprofile`/`oprofiled`/`opreport` | missing |
| `gdb` | missing |
| `strace` | missing |
| `valgrind` | missing |
| `tcpdump` | `/usr/sbin/tcpdump` |
| `tc` | `/sbin/tc` |
| `ethtool` | `/sbin/ethtool` |
| Python | 2.7 |
| `perf_event_paranoid` | absent |
| `/sys/kernel/debug` and tracing | absent |
| `/proc/config.gz` | absent |
| `/proc/kallsyms` | readable as root |
| Existing counters | `/proc/stat`, `/proc/interrupts`, `/proc/softirqs`, `/proc/net/softnet_stat`, `/proc/net/dev`, `ethtool -S`, `tc -s`, packet capture, FRR `show`, `/proc/mt7621/hw_nat` |

The presence of `tcpdump`, `tc` and `ethtool` **supersedes** the earlier
Phase VI statement that the target had none of them; they are in the root
paths on this EdgeOS image. There is still no function-level profiler:
`perf`, oprofile, gdb and strace are absent, and the kernel exposes no perf
events or debugfs tracing.

To obtain function-level hot paths, a cross-built `perf`/oprofile/gdb/strace
or a kernel with perf events/ftrace/kprobes and debug symbols would be
required. That is a kernel/tooling change outside Phase VII-B authorization;
no such change was made.

## 2. Evidence-backed optimization ranking

| Rank | Candidate | Demonstrated relevance | Expected benefit | Required work | Reversibility | Production impact | Measurement method |
|---:|---|---|---|---|---|---|---|
| 1 | `itf0` RX page pool / NAPI / softnet backlog | B2 64 B software path plateaus ~27k pps with `itf0` `page_frag_alloc` drops; B4 softnet drops/time_squeeze on the EVPN receive path | High for the software path | Driver/NAPI/page-pool change | High (bounded revert) | High (all software forwarding) | 64 B offered-load ramp; `itf0`/softnet/time_squeeze; NET_RX |
| 2 | RPS / IRQ affinity / per-CPU distribution | B4 per-CPU CPU0/2/3 40-80% with softnet drops; Ethernet IRQ on CPU0; RPS 0xe | High for the software path | Sysctl/IRQ affinity change (global; not authorized) | High | High | Per-CPU `/proc/stat`, `/proc/interrupts`, softirqs, softnet |
| 3 | VXLAN GSO/GRO/offload/queueing | B4 EVPN TCP 232-294 Mbps; host UDP bursts produce ER-X softnet drops; no hardware VXLAN offload | Medium | Kernel/driver/offload change | Low | High | EVPN TCP/UDP ramps; `tc`/`ethtool`/capture |
| 4 | Traffic generator/receiver methodology | ER-X userspace endpoint saturates one CPU; host is a virtio VM with a shared 1 GbE link and ~32 kpps receive limit; UDP is bursty | High for measurement validity | Paced generator / second host or port | High | Low | Generator/receiver capacity and pacing controls |
| 5 | Global HNAT comparison | B1/B2/B4 show the HNAT bypass and the software path boundary | High for policy/acceleration | Maintenance window and rollback | High | High | The separate procedure |
| 6 | Function-level profiling tooling | No perf/oprofile/gdb/strace; only counters/softirq/softnet | High for visibility, not directly a product gain | Tooling/kernel config | Medium | Low | Function-level profile; not available |

No claim is made that GSO, checksum offload, memory bandwidth or skb copying
is the dominant bottleneck; the evidence available is at the counter,
per-CPU, softirq/softnet and path level, not function level.

## 3. Phase VIII implementation implications

The defensible first target is the software receive path (`itf0` page
pool/NAPI/softnet backlog), then the per-CPU/IRQ distribution, then VXLAN
encap/decap/queueing. The generator/receiver methodology and the global HNAT
comparison are prerequisites/controls for measuring any of them. No kernel,
driver or global tuning change is part of Phase VII-B.
