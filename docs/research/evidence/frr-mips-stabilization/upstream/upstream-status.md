# Upstream FRR status for the MGMTd send-side alignment defect

Checked 2026-11-29 against `FRRouting/frr`.

## Exact revisions checked

| Ref | Commit |
|---|---|
| Pinned release 10.7.1 | `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` |
| Receive-side fix (PR #21651) | `ae7d79f8ff25d5750e5796567ff6317030900d40` |
| Stable backport | `5959a3d0cbc73b0c41134bf0d9944a6bd40ba510` |
| Upstream `master` at check | `cdca061f7a2762b74de636571cdafb43eab14183` |
| Upstream `stable/10.7` at check | `8e39202719216cad359e95f1b510544f1fb4dc19` |

The send-side snippet below is present in the pinned tree, `master` and
`stable/10.7` at those revisions.

## Pinned release

* Release: FRR 10.7.1, commit
  `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` (2026-08-25; published
  2026-08-31).
* The pinned tree already contains the **receive-side** correction
  `ae7d79f8ff25d5750e5796567ff6317030900d40` ("lib: fix mgmt_msg recv to
  deal with mis-alignment", PR #21651, merged 2026-04-22, fixing #20087).
  `mgmt_msg_read()` keeps one message per stream and the message header is at
  stream offset 0, so the receive path does not need the send-side fix.
  Stable backports are #21726–#21732; commit
  `5959a3d0cbc73b0c41134bf0d9944a6bd40ba510` is one of those backports.

## Send-side defect remains

Both upstream `master` and `stable/10.7` still contain the unaligned typed
store in `mgmt_msg_send_msg()`:

```c
/* We have a stream with space, pack the message into it. */
mhdr = (struct mgmt_msg_hdr *)(STREAM_DATA(s) + s->endp);
mhdr->marker = MGMT_MSG_MARKER(version);
mhdr->len = mlen;
stream_forward_endp(s, sizeof(*mhdr));
```

`endp` advances by `sizeof(struct mgmt_msg_hdr) + payload_len`; a payload
length that is not a multiple of 4 leaves the next header misaligned. On
MIPS32 the `mhdr->len` store becomes `sw s6,4(v0)` and raises SIGBUS.

No upstream issue or pull request addressing this send-side store was found
in the GitHub issue search on 2026-11-29. The referenced
#20087/#21651/#20985 work is the receive-side fix, and commit `5959a3d` is its
stable backport; neither changes the send path.

## Consequence

The correction is a new, minimal, architecture-independent change; it is not
a duplicate of an existing upstream fix. The contribution package is in
`test/research/frr-mips-align/`.
