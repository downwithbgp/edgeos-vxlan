# edgeos-frr-runtime sanitized evidence

This directory contains sanitized summaries from the Phase IX-B
implementation.  Raw build trees, the `.deb`, the corresponding-source
archive, qemu logs, the retained firmware rootfs and the independent GoBGP
binaries are outside Git.

| File | Scope |
|---|---|
| `package-identity.txt` | Final package and manifest identities. |
| `target-lifecycle-summary.txt` | Target-compatible dpkg 1.18.25 lifecycle suite (`S`/`A`), 55/55 checks. |
| `runtime-qualification.txt` | Package-installed MIPS control plane: coherent mgmtd phase, the qemu-user netlink overrun that terminates zebra, and the documented no-mgmtd diagnostic baseline used to keep BGP/EVPN route exchange observable.  The EVPN peer is GoBGP 3.37.0. |
| `alignment-regression.txt` | `test_mgmt_msg` against the packaged `libfrr`. |
| `reproducibility.txt` | Three independent clean builds, including one from the final branch head. |
| `SHA256SUMS` | Digests of the files in this directory. |

## Interpretation

* `S` is emulated target userspace in a disposable chroot under
  `qemu-mipsel-static`; it is not `H` physical ER-X evidence.
* The target lifecycle suite uses the real target `dpkg` and the package
  maintainer scripts.  It does not use a generic modern Debian dpkg.
* The runtime qualification uses the actual package-installed MIPS
  executables and libraries.  It does not stage separately built research
  binaries.
* `runtime-qualification.txt` records a single run with two distinct
  phases.  The coherent mgmtd phase passes: mgmtd initializes, opens its
  VTY/frontend/backend sockets, vtysh reads it, zebra creates
  `zserv.api` and registers with mgmtd.  Zebra then terminates on the
  known qemu-user `netlink-dp-in recvmsg overrun: Invalid argument`,
  which FRR treats as unrecoverable; this is a qemu-user limitation, not
  an ER-X kernel finding, and the run skips the checks that require a
  live zebra.
* After that overrun the run continues on the no-mgmtd diagnostic
  baseline to keep BGP/EVPN route exchange observable.  Stopping mgmtd
  produces the known BE-client/NB_OP_CHANGE retry behavior, recorded as
  the `management transaction is not visible`, `NB_OP_CHANGE` and
  `backend-client error loop` failures.  That baseline is a diagnostic
  workaround, not a supported configuration, and it is not presented as
  one.  The two phases are not combined into a claim of complete
  coherent packaged-runtime qualification.
* EVPN type 2 MAC-only was not originated by the GoBGP CLI (it requires a
  MAC and an IP).  The retained native-FRR research record covers MAC-only
  origination; this phase does not claim a fresh package-installed MAC-only
  exchange.
* QEMU user-mode is not the ER-X vendor kernel.  VXLAN/FDB/forwarding
  qualification remains physical IX-D work.
