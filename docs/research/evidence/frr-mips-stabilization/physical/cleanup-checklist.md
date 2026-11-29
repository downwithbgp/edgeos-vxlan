# Phase VI cleanup and production-restoration checklist

To be completed after the physical experiments. Raw production configuration,
routing tables and firewall rules are retained privately off-repository; this
checklist records only the verification result.

## Experimental teardown

- [ ] Stop sampler, watchdog and mgmtd/zebra/bgpd.
- [ ] Unmount the chroot `proc`, `dev`, `var/run/frr`, `var/log/frr`.
- [ ] Delete only namespace `vxres6` (removes `mv6`, `bre6`, `vxe6`, `tne6`).
- [ ] Remove `/root.dev/vxres-20261129b` and `/tmp/vxres6`.
- [ ] Remove reference containers `vxref6a`, `vxref6b`, `vxref6c`/GoBGP and
      their host-created macvlans; no Docker macvlan network remains.
- [ ] Remove any target capture helper or temporary packet file.
- [ ] Preserve evidence and logs already copied off-device.

## Production verification

- [ ] `/config/config.boot` SHA-256 and size match H0 (allow a legitimate
      configuration change only if the maintainer made one; record it).
- [ ] No experimental namespace, interface, address, route or rule remains in
      the default namespace.
- [ ] Production interfaces and Route64 VXLAN unchanged.
- [ ] Production BGP session state is consistent with H0 (allow legitimate
      dynamic changes; do not overwrite with a historical snapshot).
- [ ] Firewall rule/ipset counts and hashes are consistent with H0 after
      stripping counters.
- [ ] `MemAvailable`, load and NAND free recover toward H0.
- [ ] Kernel log has no OOM, alignment, call-trace or watchdog errors.
- [ ] No experimental processes, staging directories or tmpfs files remain.
- [ ] Management connectivity and representative production forwarding work.

## Evidence

Store the sanitized result in
`docs/research/evidence/frr-mips-stabilization/physical/cleanup.md`; retain the
raw output privately. If any check cannot be positively verified, record the
exact unresolved condition instead of claiming cleanup.
