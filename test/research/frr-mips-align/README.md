# FRR `mgmt_msg` send-side alignment helper

This directory contains the minimal reproduction and the standalone upstream
patches for the FRR 10.7.1 MGMTd send-side alignment defect. It is research
tooling, not CI infrastructure.

## Defect

`lib/mgmt_msg.c:mgmt_msg_send_msg()` appends a `struct mgmt_msg_hdr` at the
current stream `endp`. Messages are packed without padding, so an odd payload
length leaves the next header misaligned. The typed store is undefined
behaviour; on MIPS32 it raises SIGBUS at the `mhdr->len` store.

## Files

| File | Purpose |
|---|---|
| `mgmt_align_probe.c` | Minimal probe calling the real `libfrr` `mgmt_msg_send_msg()` with a 1-byte then a 4-byte message; prints layout and serialized bytes. |
| `patches/0001-...patch` | `lib/mgmt_msg.c`: build the header in an aligned local object and `memcpy()` it into the stream. |
| `patches/0002-...patch` | `tests/lib/test_mgmt_msg.{c,py}` and `tests/lib/subdir.am`: regression test for aligned/misaligned append points, byte-exact framing and stream rotation. |

The patches apply to FRR `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`
(10.7.1).

## Probe build and run

Use the same cross toolchain, generated headers and staged runtime closure as
`test/research/frr-mips-build/`. Generic example:

```bash
SRC=/path/to/frr-10.7.1
BUILD=/path/to/cross-build
STAGE=/path/to/staged-rootfs

mipsel-linux-gnu-gcc -O2 -g \
  -I"$BUILD" -I"$SRC" -I"$STAGE/usr/include/frr" -I"$STAGE/usr/include/frr/lib" \
  -o mgmt_align_probe mgmt_align_probe.c \
  -L"$STAGE/usr/lib/mipsel-linux-gnu" \
  -Wl,-rpath-link,"$STAGE/usr/lib/mipsel-linux-gnu:$STAGE/lib/mipsel-linux-gnu" \
  -lfrr -lyang -ljson-c -lpcre2-8 -lm -lpthread -lrt -lcrypt -ldl -latomic

# With the unpatched library: SIGBUS (exit 135) when the second header at
# stream offset 9 is written.
# With the patched library: prints the 21 serialized bytes and exits 0.
qemu-mipsel-static -L "$STAGE" ./mgmt_align_probe
```

The observed fault is `sw s6,4(v0)` in `mgmt_msg_send_msg`, with
`v0 = 0x...069` (offset 9, mod 4 = 1) and `s6 = 0x0c`; the required alignment
of `struct mgmt_msg_hdr` is 4. The patched MIPS code uses `swl`/`swr`.

## Regression test

The test source in patch 0002 follows FRR's `tests/lib` conventions. Build it
with the supported build tree and run the real binary:

```bash
make tests/lib/test_mgmt_msg
tests/lib/.libs/test_mgmt_msg
```

With the corrected `libfrr` it prints `mgmt_msg tests passed` and exits 0.
Linked against the unpatched library on strict-alignment MIPS it raises
SIGBUS at the second header. On x86, a `-fsanitize=undefined
-fno-sanitize-recover=alignment` build of `lib/mgmt_msg.c` reports the
misaligned member access at `mgmt_msg_send_msg` for the unpatched source and
passes for the patched source.

## Upstream submission state

The patch files use a transparent placeholder author and intentionally contain
no `Signed-off-by` or DCO certification. The maintainer must re-author, certify
the DCO and add their own sign-off before submission. See
`PATCH-REVIEW.md` and `UPSTREAM-SUBMISSION-PLAN.md`.

The regression wrapper was executed through FRR's `TestMultiOut`/pytest path
with the actual MIPS test ELF under qemu (`1 passed`), in addition to the
direct ELF runs described above.

## Evidence

`docs/research/evidence/frr-mips-stabilization/` contains the probe/gdb
output, disassembly, UBSan output, patch identities and build manifest.
