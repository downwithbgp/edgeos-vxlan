# FRR MIPS stabilization evidence index

This directory holds the sanitized evidence for
[`docs/research/frr-mips-stabilization.md`](../../frr-mips-stabilization.md).
Raw production configuration, private addresses, credentials, raw packet
captures and sysroots are retained privately off-repository.

| Path | Content |
|---|---|
| `alignment/` | Minimal `mgmt_msg_send_msg` probe, gdb SIGBUS capture, original/patched disassembly, UBSan before/after, source excerpt. |
| `build/` | Source patch commits, configure line, compiler flags, binary hashes/build IDs, ELF/ABI checks, three-way footprint, reusable-harness validation. |
| `offdevice/` | Corrected MIPS runtime: mgmtd/zebra/bgpd/vtysh, config transaction, restart, GoBGP EVPN session and routes; qemu netlink boundary. |
| `physical/` | Sanitized H0 baseline, aggregate resource budget, 5/30/120-minute stability, multipoint/withdrawal/mobility, route scaling, target capture/kernel observations and cleanup. |
| `physical/phase8/` | Sanitized multipoint, withdrawal, mobility and application-delivery logs. |
| `physical/phase9/` | Sanitized 10/100/1,000-route scaling and forwarding-under-load logs. |
| `upstream/` | Upstream defect status with exact revisions, PRs and refs. |
| `SHA256SUMS` | Checksums of the committed evidence files. |
