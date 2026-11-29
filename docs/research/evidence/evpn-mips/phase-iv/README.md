# Evidence index — Phase IV FRR MIPS feasibility

This directory contains the retained evidence for
[`docs/research/frr-mips-feasibility.md`](../../../frr-mips-feasibility.md).
It is a local research record, not a release artifact.

## Provenance

* Base main: `38158b2e6cffacb460159af48f38d6561995634b`
* Research branch: `research/frr-mips-feasibility`
* FRR: `frr-10.7.1`, commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`
* Target rootfs: EdgeOS `EdgeRouter.ER-e50.v3.0.1.5862409.250924.1407`
  (not committed; artifact hashes in `elf/target-artifacts.sha256`)
* Emulator: `qemu-mipsel-static` 8.2.2
* Native reference: x86_64 FRR 10.7.1 image `evpn-frr-lab:10.7.1`

## Contents

| Path | Contents |
|---|---|
| `build/` | source manifest, blocker analysis, configure/make/install logs for the `--disable-vtysh` failure and the vtysh build |
| `elf/` | target ABI, target artifact hashes, deployed ELF inventory, GLIBC symbol version audit, dependency identities |
| `bgp/` | final MIPS BGP/EVPN state, withdrawal/recovery states, wire decode, representative pcap |
| `resource/` | workload resource measurements, W3 full guest memory, deployment footprint |
| `ownership/` | limited `RTPROT_ZEBRA` and two-zebra namespace controls |
| `configs/` | MIPS FRR, native FRR and GoBGP configurations used in the experiments |
| `logs/` | selected MIPS and native bgpd logs |

The pcap is a small representative capture (3.5 KB), not a bulk trace.  Large
build trees, sysroots, dependency archives, qemu images and live credentials
are deliberately not committed.  `SHA256SUMS` records the file hashes.

## Classification

The MIPS protocol evidence is `A`/`N6`: automated off-device execution under
qemu-user with the EdgeOS userspace loader/libc, in isolated IPv6-only network
namespaces, against the host 6.8 kernel.  It is not target-kernel or `H`
evidence.  Source/ownership claims are `I`; unavailable experiments are `—`.
