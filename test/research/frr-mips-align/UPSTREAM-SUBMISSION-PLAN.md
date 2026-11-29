# Upstream FRR submission plan

**Status:** prepared for maintainer review; no upstream issue, fork or pull
request has been created. No DCO certification is included in the package.

## Current upstream state

| Ref | Commit |
|---|---|
| FRR 10.7.1 (pinned) | `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` |
| Upstream `master` at check | `cdca061f7a2762b74de636571cdafb43eab14183` |
| Upstream `stable/10.7` at check | `8e39202719216cad359e95f1b510544f1fb4dc19` |
| Receive-side fix (PR #21651) | `ae7d79f8ff25d5750e5796567ff6317030900d40` |
| Stable backport | `5959a3d0cbc73b0c41134bf0d9944a6bd40ba510` |

The send-side `mhdr = (struct mgmt_msg_hdr *)(STREAM_DATA(s) + s->endp)`
store is still present in `master` and `stable/10.7`. The GitHub issue search
(2026-11-29) found no send-side correction; #20985/#21651 are the receive-side
work. The proposed change is therefore new, not a duplicate.

## Target branch and series

FRR's developer workflow says the base branch for new contributions and
non-critical bug fixes is **`master`**; a `stable/10.7` backport is requested
after merge, following the maintainers' normal backport process.

Two commits, in order:

1. `lib: mgmt_msg: avoid unaligned send-side header store`
2. `tests: lib: add mgmt_msg send-path serialization test`

The subjects use the required subsystem prefix, imperative mood and no
trailing period. The full messages are in `upstream-commit-messages.md` and
the patch files.

## Contribution requirements

* **DCO:** FRR requires a `Signed-off-by` line in every patch; the DCO is the
  contributor's certification. The package intentionally contains no
  `Signed-off-by` and no fabricated identity. The maintainer must re-author
  the commits, certify the DCO and add their own sign-off. Code without a
  proper sign-off cannot be merged.
* **PR target:** `master`; a separate request can ask for `stable/10.7`
  backport after merge.
* **Commit/PR description:** title, blank line, 72-column body, imperative
  voice; the PR description should restate/summarize the commits. The proposed
  PR description is `PR-DESCRIPTION.md`.
* **Attribution:** credit the earlier receive-side work
  `ae7d79f8` / PR #21651 / issue #20087, and its authors/co-developers, for
  the related fix. Do not imply they authored the send-side change. The
  send-side correction and test are new.
* **Tests:** run the applicable FRR regression path (`make check` or the
  targeted `tests/lib/test_mgmt_msg` plus `TestMultiOut` wrapper) before
  submission. The package's evidence shows:
  * unpatched MIPS: SIGBUS at `mgmt_msg_send_msg`;
  * patched MIPS: test passes;
  * unpatched UBSan: misaligned-access report; patched: pass;
  * FRR `TestMultiOut`/pytest wrapper with the MIPS ELF under qemu: `1 passed`.

## Submission steps for the maintainer

1. Review `PATCH-REVIEW.md`, the two patches and the evidence in
   `docs/research/evidence/frr-mips-stabilization/`.
2. Re-author the two commits under the submitting contributor's identity and
   add `Signed-off-by` (DCO certification). Do not copy the placeholder
   author or add a sign-off without the contributor's authorization.
3. Run the targeted FRR regression and the applicable CI checks from a clean
   FRR tree.
4. Open a PR to `master` with the proposed title/description; no PR is opened
   by this repository.
5. After merge, request the `stable/10.7` backport through the normal
   maintainer process.

## Exact package identities

* Patch 0001 SHA-256:
  `c5a3d748e4f441b53f9e71ef9473175ad75d561c48a9676da200f0715c4a28eb`
* Patch 0002 SHA-256:
  `b54037ff271a46cc6c36c9d68fcfcfa0f42dd7c5a5b50879e9dedfee91d42df7`
* Pinned source: `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1`
