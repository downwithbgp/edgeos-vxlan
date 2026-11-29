# Proposed upstream FRR contribution

Base: `FRRouting/frr` `frr-10.7.1`, commit
`f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`. The patches in `patches/` are
`git format-patch` output with a transparent placeholder author and
**intentionally no `Signed-off-by` or DCO certification**. A maintainer must
re-author, certify the DCO and add their own sign-off before submission; no
public fork, issue or pull request was created.

## 0001 — library correction

```text
lib: mgmt_msg: avoid unaligned send-side header store

mgmt_msg_send_msg() appends struct mgmt_msg_hdr at the current stream
endp.  Messages are packed back-to-back with no padding, so a payload
whose length is not a multiple of the header alignment leaves the next
header at an unaligned offset.  Casting that address to struct
mgmt_msg_hdr * and storing the fields is undefined behaviour and raises
SIGBUS on strict-alignment architectures.  On MIPS32 the store of
mhdr->len compiles to `sw s6,4(v0)` and faults when endp is not 4-byte
aligned.

Build the header in a naturally aligned local object and copy it into
the stream with memcpy().  GCC lowers the 8-byte copy to swl/swr on
MIPS, and the serialized bytes are unchanged.
```

## 0002 — regression test

```text
tests: lib: add mgmt_msg send-path serialization test

Exercise message headers appended at every alignment residue class,
verify byte-exact framing, and cover stream rotation at the maximum
message size.  The previous implementation raises SIGBUS on
strict-alignment MIPS and is reported by UBSan alignment checking on
x86; the corrected implementation passes.
```

## Suggested issue report

A concise issue can cite:

* affected revisions: 10.7.1 (`f8c0b08`) and current `master`/`stable/10.7`;
* the send-side store at `lib/mgmt_msg.c:329-331`;
* the MIPS32 fault `sw s6,4(v0)` at a header appended at stream offset 9;
* the receive-side fix `ae7d79f8` (#21651) as related but not sufficient;
* the minimal real-`libfrr` reproduction and the regression test;
* before/after strict-alignment MIPS and UBSan results in this repository.

The contribution is independent of the EdgeOS research tooling: it changes
only `lib/mgmt_msg.c` and `tests/lib/`.
