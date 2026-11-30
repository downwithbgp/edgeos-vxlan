# edgeos-frr-runtime sanitized evidence

This directory contains sanitized summaries from the Phase IX-B
implementation.  Raw build trees, the `.deb`, the corresponding-source
archive, qemu logs, the retained firmware rootfs and the independent GoBGP
binaries are outside Git.

| File | Scope |
|---|---|
| `package-identity.txt` | Final package and manifest identities. |
| `target-lifecycle-summary.txt` | Target-compatible dpkg 1.18.25 lifecycle suite (`S`/`A`), 52/52 checks. |
| `runtime-qualification-mgmtd.txt` | Package-installed MIPS control plane with mgmtd running; the EVPN peer is GoBGP 3.37.0. |
| `runtime-qualification-no-mgmtd.txt` | qemu workaround phase used to keep zebra alive for BGP/EVPN route exchange; not a supported runtime mode. |
| `alignment-regression.txt` | `test_mgmt_msg` against the packaged `libfrr`. |
| `reproducibility.txt` | Two independent clean builds. |
| `SHA256SUMS` | Digests of the files in this directory. |

## Interpretation

* `S` is emulated target userspace in a disposable chroot under
  `qemu-mipsel-static`; it is not `H` physical ER-X evidence.
* The target lifecycle suite uses the real target `dpkg` and the package
  maintainer scripts.  It does not use a generic modern Debian dpkg.
* The runtime qualification uses the actual package-installed MIPS
  executables and libraries.  It does not stage separately built research
  binaries.
* The `runtime-qualification-mgmtd.txt` run shows two failures caused by
  the test's command choice (`show bgp l2vpn evpn neighbors` is not a valid
  FRR 10.7.1 command, and `show interface lo description` is not a valid
  command).  The protocol evidence in the same run (session, type 3, type 2
  MAC/IP, withdrawal, recovery) is valid; the test commands were corrected
  afterwards.  It also records the qemu-user netlink overrun that stops
  zebra after mgmtd registration.
* The `runtime-qualification-no-mgmtd.txt` run is a workaround to keep
  zebra alive for route exchange.  Stopping mgmtd produces the known
  BE-client/NB_OP_CHANGE retry behavior; it is not a supported configuration
  and is not presented as one.
* EVPN type 2 MAC-only was not originated by the GoBGP CLI (it requires a
  MAC and an IP).  The retained native-FRR research record covers MAC-only
  origination; this phase does not claim a fresh package-installed MAC-only
  exchange.
* QEMU user-mode is not the ER-X vendor kernel.  VXLAN/FDB/forwarding
  qualification remains physical IX-D work.
