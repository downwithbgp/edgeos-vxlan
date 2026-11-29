# Proposed PR description

**Title:** `lib: mgmt_msg: avoid unaligned send-side header store`

**Base:** `FRRouting/frr` `master` at `cdca061f7a2762b74de636571cdafb43eab14183`
(or `stable/10.7` at `8e39202719216cad359e95f1b510544f1fb4dc19`); the patch
applies to the pinned 10.7.1 commit
`f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`.

**DCO:** the package intentionally contains no `Signed-off-by`/DCO
certification. The maintainer must re-author, certify the DCO and add their
own sign-off before submission.

## Problem

`mgmt_msg_send_msg()` appends `struct mgmt_msg_hdr` directly into a shared
output stream at the current `endp`. Messages are packed without padding, so
a payload whose length is not a multiple of the header alignment leaves the
next header misaligned. Casting the address to `struct mgmt_msg_hdr *` and
storing `marker`/`len` is undefined behaviour.

On MIPS32 the `mhdr->len` store compiles to `sw s6,4(v0)` and raises SIGBUS
when the header is appended at a misaligned offset. The failure is
reproducible with a 1-byte message followed by a 4-byte message: the second
header starts at stream offset 9.

The existing receive-side correction (`ae7d79f8`, PR #21651, fixing #20087)
is necessary but does not cover this send-side store.

## Fix

Build the header in a naturally aligned local object and `memcpy()` it into
the stream:

```c
{
    struct mgmt_msg_hdr hdr = {
        .marker = MGMT_MSG_MARKER(version),
        .len = mlen,
    };
    memcpy(STREAM_DATA(s) + s->endp, &hdr, sizeof(hdr));
}
stream_forward_endp(s, sizeof(struct mgmt_msg_hdr));
```

GCC lowers the 8-byte copy to `swl`/`swr` on MIPS; the serialized bytes,
framing, field layout and queue behaviour are unchanged. No architecture
special-casing, packing or disabled check is introduced.

## Regression test

`tests/lib/test_mgmt_msg.c` exercises aligned and misaligned append offsets,
all alignment residue classes, byte-exact framing and stream rotation. It is
registered in `tests/lib/subdir.am` with a `tests/lib/test_mgmt_msg.py`
wrapper.

Before/after:

* unpatched real `libfrr` on strict-alignment MIPS: SIGBUS (exit 135);
* patched: `mgmt_msg tests passed`, exit 0;
* unpatched source under x86 UBSan alignment checking: misaligned member
  access at `mgmt_msg_send_msg`; patched: pass;
* existing `tests/lib/test_stream`: pass;
* FRR `TestMultiOut`/pytest wrapper with the actual MIPS ELF under qemu:
  `1 passed`.

## Testing performed

* FRR 10.7.1 MIPS cross-build (Debian 9 crossenv, GCC 6.3.0,
  `-march=mips32r2 -mfpxx -O2`), ELF32 o32, loader `/lib/ld.so.1`,
  max GLIBC 2.19 against target 2.24.
* Coherent `--enable-mgmtd` build and off-device runtime qualification
  (mgmtd, zebra, bgpd, vtysh, configuration transaction, ZAPI, IPv6 BGP
  EVPN, restart).
* Physical EdgeRouter X 4.14.54-UBNT: mgmtd backend registration, no SIGBUS,
  no northbound loop, established IPv6 EVPN and working tenant forwarding.
* No public PR was created; this is a maintainer-review package.
