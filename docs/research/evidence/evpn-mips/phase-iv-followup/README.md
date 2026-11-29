# Evidence index — Phase IV MGMTd follow-up

Retained evidence for
[`docs/research/frr-mips-mgmtd-followup.md`](../../../frr-mips-mgmtd-followup.md).

## Provenance

* Base main: `38158b2e6cffacb460159af48f38d6561995634b`
* Accepted Phase IV head: `fa967305eed34cf392f65176c8aaa955ad13d37b`
* FRR: `frr-10.7.1`, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`
* Emulator: `qemu-mipsel-static` 8.2.2
* Target libc/loader: EdgeOS 3.0.1 `glibc 2.24-11+deb9u4`, `/lib/ld.so.1`
* Native comparison: x86_64 FRR 10.7.1

## Contents

| Path | Contents |
|---|---|
| `build/` | baseline identity manifest, baseline configure invocation, coherent mgmtd variant hashes/configure and size deltas |
| `sigbus/` | baseline reproduction, coherent-variant reproduction, GDB registers/backtrace/instruction, native x86 comparison |
| `mgmtd/` | mgmtd-only startup, sockets, vtysh, steady-state and restart log |
| `netlink/` | qemu `-strace` excerpt showing NETLINK_ROUTE vs NETLINK_GENERIC and EOPNOTSUPP |
| `resource/` | corrected mgmtd footprint, mgmtd/bgpd/zebra RSS/PSS and guest memory |
| `bgp/` | coherent-build IPv6 BGP/EVPN revalidation with type 2 withdrawal/recovery |
| `configs/` | MIPS zebra/bgpd/vtysh configurations used in revalidation |

The smallest alignment correction is documented in the follow-up record. It was
not adopted into the accepted baseline and was not runtime-qualified.

## Classification

The MIPS results remain `A`/`N6`: qemu-user against the host 6.8 kernel with the
EdgeOS userspace loader/libc, in isolated IPv6 namespaces. No target-kernel or
`H` hardware evidence is present. SHA-256 hashes are in `SHA256SUMS`.
