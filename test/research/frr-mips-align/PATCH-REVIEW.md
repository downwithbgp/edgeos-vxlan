# Independent patch review

Reviewed against FRR `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` (10.7.1).
The patches were also checked against current upstream `master`
`cdca061f7a2762b74de636571cdafb43eab14183` and `stable/10.7`
`8e39202719216cad359e95f1b510544f1fb4dc19`; the affected send-side code is
unchanged there.

## Patch 0001 — `lib/mgmt_msg.c`

SHA-256: `c5a3d748e4f441b53f9e71ef9473175ad75d561c48a9676da200f0715c4a28eb`

**C semantics.** `struct mgmt_msg_hdr` is two `uint32_t` members (`marker` at
offset 0, `len` at offset 4), size 8, alignment 4, with no padding. The patch
constructs a naturally aligned local object and initializes both members in
the declaration. It then copies exactly `sizeof(hdr)` bytes with `memcpy` into
`STREAM_DATA(s) + s->endp`.

* No typed pointer to potentially unaligned stream storage remains on the send
  path; the old `struct mgmt_msg_hdr *mhdr` pointer and member stores are
  removed.
* `memcpy` is defined for object representations and does not require the
  destination to satisfy `struct mgmt_msg_hdr` alignment. The source is an
  aligned local object.
* Both members are initialized; there is no padding to disclose and no
  uninitialized byte in the copied 8 bytes.
* `mlen` remains `len + sizeof(struct mgmt_msg_hdr)`; `marker` remains
  `MGMT_MSG_MARKER(version)`; the length field remains `mlen`.
* `stream_forward_endp` advances by the same 8 bytes; payload copy, `endp`
  handling and stream/queue selection logic are untouched.
* The receive paths still access headers at stream offset 0 (guaranteed by the
  existing one-message-per-stream receive fix); no new unaligned typed access
  is introduced.

**Generated code.** MIPS32 disassembly of the patched
`mgmt_msg_send_msg` writes the header with `swl`/`swr` pairs. There is no
plain `sw` to the stream destination; the compiler cannot assume destination
alignment. No architecture-specific code was added.

## Patch 0002 — regression test

SHA-256: `b54037ff271a46cc6c36c9d68fcfcfa0f42dd7c5a5b50879e9dedfee91d42df7`

`tests/lib/test_mgmt_msg.c` uses `memcpy` to read 32-bit fields from possibly
unaligned serialized storage, so the test itself does not introduce the UB it
is checking. It covers:

* naturally aligned first message;
* append offsets after payload lengths 1, 3, 5, 2, 7 and 4 (all alignment
  residue classes);
* byte-exact framing against a locally constructed expected buffer;
* stream rotation at the maximum message size and multiple queued streams;
* `ntxm` accounting.

The test is registered in `tests/lib/subdir.am` as a `check_PROGRAMS` entry and
uses `tests/lib/test_mgmt_msg.py` with `frrtest.TestMultiOut`. It was executed
through that FRR pytest/`TestMultiOut` path with the actual MIPS test ELF under
qemu: `1 passed`. The ELF was also run directly against unpatched and patched
libraries.

## Before/after results

| Configuration | Unpatched | Patched |
|---|---|---|
| Real `libfrr`, strict-alignment MIPS | SIGBUS, exit 135, `sw s6,4(v0)` at stream offset 9 | `mgmt_msg tests passed`, exit 0 |
| x86 UBSan alignment build | misaligned member access at `mgmt_msg_send_msg` | pass |
| `tests/lib/test_stream` on MIPS | not affected | pass |
| FRR `TestMultiOut` wrapper (MIPS ELF under qemu) | not run | `1 passed` |

The MIPS test ELF built in the harness had SHA-256
`2df5163a546337f56eccabb02fba1496f87fbf4c1f4dc9062d7acd58784e8734`.

## Findings

No correctness blocker was found. The only submission prerequisites are
process matters: the patch headers use a transparent placeholder author and
intentionally contain **no** `Signed-off-by`/DCO certification; the maintainer
must re-author, certify the DCO and add their own sign-off. No unrelated FRR
refactoring is included.

`git apply --check` succeeds for both patches against the pinned tree.
