# Repository governance and release trust boundaries

**Status:** enforced 2026-11-28. Release publication remains **disabled**.
**Scope:** repository-level controls that enforce the trust boundaries of the trusted release
lifecycle. The lifecycle itself is described in
[`trusted-release-lifecycle.md`](trusted-release-lifecycle.md) and
[`release-candidate-ipv6-qualification.md`](release-candidate-ipv6-qualification.md).
**Related:** [`release-activation-runbook.md`](release-activation-runbook.md),
[`engineering-backlog.md`](engineering-backlog.md).

## 1. Enforced configuration

| Control | Configuration |
|---|---|
| `main` branch ruleset | `main-protection`, id `28310660`, active |
| Release tag ruleset | `release-tag-protection`, id `28310676`, active |
| Publication environment | `release-publication` (required reviewer, `main`-only) |
| Actions | selected GitHub-owned actions; full-length SHA pinning required |
| Merge methods | merge commit only; squash/rebase disabled |
| Immutable releases | enabled 2026-11-28 (future releases only) |

Both rulesets have no bypass actors; `current_user_can_bypass` is `never` for the administrator
account.

## 2. Main branch protection

The `main-protection` ruleset targets `refs/heads/main` and enforces:

- changes through pull requests (zero independent approvals required);
- merge commits only (`allowed_merge_methods: ["merge"]`);
- the three required checks in §3, bound to GitHub Actions (`integration_id` 15368);
- branches must be up to date with `main` before merging (`strict_required_status_checks_policy`);
- deletion and non-fast-forward updates prohibited.

Direct pushes to `main`, force-pushes, squash merges and rebase merges are not available. The
repository-level merge settings match: `allow_merge_commit=true`, `allow_squash_merge=false`,
`allow_rebase_merge=false`, `allow_update_branch=true`, `delete_branch_on_merge=false` (merged
development branches are retained for deliberate cleanup).

## 3. Required checks and their scope

| Context | Workflow job | Source | Executes on PR |
|---|---|---|---|
| `Static analysis` | `ci.yml` `lint` | GitHub Actions, integration `15368` | yes |
| `Build and validate packages` | `ci.yml` `package` | GitHub Actions, `15368` | yes |
| `Reproducibility verification` | `ci.yml` `reproducibility` | GitHub Actions, `15368` | yes |
| `Published-release fixtures` | `ci.yml` `published-fixtures` | GitHub Actions | no (`if: github.event_name != 'pull_request'`) |
| `Network-namespace dataplane` | `ci.yml` `dataplane` | GitHub Actions | no (same guard) |
| `IPv6-only qualification` | `ci.yml` `ipv6-only` | GitHub Actions | no (same guard) |

`Static analysis` covers actionlint, the offline zizmor audit, ShellCheck, Perl syntax and the
release-contract fixtures. `Build and validate packages` covers the off-device suite, the canonical
build, artifact and metadata validation, negative fixtures and lintian. `Reproducibility
verification` compares two canonical builds.

The privileged dataplane, published-release and IPv6-only jobs are deliberately **not** PR-required.
GitHub treats conditionally skipped jobs as successful, so requiring them would assert an
enforcement that does not occur. They run on trusted pushes to `main` and must be green before a
release candidate is dispatched.

**Integration ID.** `15368` identifies the GitHub Actions check-run reporting integration. It is not
an immutable workflow implementation: the check contexts are workflow job names and can change if a
job is renamed. A rename requires a deliberate ruleset update; check-name drift is covered in §11.

## 4. Privileged post-merge qualification

After a merge to `main`, `ci.yml` runs the privileged jobs that PRs intentionally skip:

- `Published-release fixtures` (historical release verification);
- `Network-namespace dataplane` (dual-stack namespace dataplane);
- `IPv6-only qualification` (Level B N6-R-P, packet capture, packaged reconciler evidence).

These are mandatory for release eligibility. A release candidate must not be dispatched from a
`main` revision whose post-merge CI is red or incomplete. Candidate construction and qualification
remain governed by `release.yml` and the candidate-bound gates; they are not merge gates.

## 5. Release-tag protection

The `release-tag-protection` ruleset targets `refs/tags/v*` and:

- prohibits updates (moving a tag), deletion and non-fast-forward changes;
- has no bypass actors;
- does **not** prohibit creation, so the maintainer can create the authorized tag at commit B of
  the canonical release-preparation flow.

Existing tags `v0.1.0`–`v0.3.0` are covered for update and deletion. No tag was created, moved or
deleted while applying this configuration, and no destructive tag test was performed.

## 6. Publication environment

`release-publication` is configured with:

- required reviewer: `downwithbgp` (user id `18541730`);
- self-review permitted (`prevent_self_review: false`);
- wait timer 0;
- deployment restricted to the `main` branch (custom branch policy id `68672793`);
- administrative bypass disabled (`can_admins_bypass: false`);
- no secrets and no environment variables.

The environment is referenced only by the `publish` job in `release.yml`, which itself requires
`workflow_dispatch`, `mode=promote`, `dry_run=false`, `refs/heads/main`, a preflight file, and
`confirm_publish=PUBLISH`.

**What the approval means.** The approval is a human confirmation boundary, not independent review.
The environment's branch restriction limits the deployment ref; it does not bind the environment
exclusively to one workflow file. Before approving, the maintainer must inspect the requesting
workflow, source revision, candidate identity and applicable release evidence. Repository
administrators retain the ability to reconfigure the environment; the environment is not a defense
against the administrator account.

Create the environment before any `mode=promote` dispatch: a workflow that references a missing
environment causes GitHub to create it without protection rules.

## 7. Immutable releases

GitHub immutable releases are enabled for the repository (verified `enabled: true`,
`enforced_by_owner: false`). For releases published while enabled:

- release assets cannot be modified or deleted;
- the associated tag cannot be moved or deleted while the release exists;
- title, notes, pre-release/latest flags remain editable;
- a release attestation is generated.

Draft-first publication remains compatible: assets are attached and verified on a mutable draft,
then the draft is published. **Immutability applies to future releases only.** `v0.3.0` was
published before enabling and reports `immutable: false`; it is not retroactively protected and its
assets and checksums remain unchanged. `IMMUTABLE_RELEASES_CONFIRMED` is **not** set by this
configuration; it requires separate verification after enabling.

## 8. Actions and credential boundaries

- Actions enabled; allowed actions restricted to GitHub-owned actions; verified third-party actions
  are not permitted; no additional patterns are allowed.
- Full-length commit SHA pinning is required at repository level; all current workflows use
  SHA-pinned `actions/*` references.
- Fork pull-request workflow approval: **all external contributors**.
- Default workflow token permissions: `read`; GitHub Actions cannot create or approve pull requests.
- Existing job-level permissions are unchanged; OIDC and attestation permissions remain limited to
  the candidate/finalize and gated image-publication paths; publication remains behind the
  environment.

If a required action is blocked by the allowed-actions policy, do not silently weaken the policy.
Add only the precise GitHub-owned action or, if unavoidable, a verified action with maintainer
approval and a documented reason.

## 9. Single-maintainer trust model

The repository has one administrator (`downwithbgp`). Therefore:

- PRs are required for traceability, but zero independent approvals are required;
- the publication environment uses the maintainer as reviewer and permits self-review;
- the approval is a deliberate confirmation step, not separation of duties;
- no fictitious second reviewer or independent approval is claimed.

If a second maintainer joins, set `required_approving_review_count: 1`, enable
`prevent_self_review`, and add both users as environment reviewers.

## 10. Maintainer review policy for security-sensitive changes

The following paths require explicit maintainer review in addition to green checks, because the
checks themselves execute repository-controlled workflow code:

- `.github/workflows/**` and `.github/actions/**`;
- `release/**` (release policy, candidate schema);
- `scripts/build-release-candidate.sh`, `scripts/validate-candidate.sh`,
  `scripts/check-release-gates.sh`, `scripts/promote-release.sh`, `scripts/verify-attestations.sh`;
- `scripts/validate-ipv6-qualification-evidence.py` and the qualification harness
  (`test/ipv6-only-netns.sh`, `test/lib/ipv6-*`);
- `install.sh`, `debian/**` and the package payload;
- `AGENTS.md`, `CONTRIBUTING.md` and this document.

With one maintainer, "review" is a recorded, deliberate self-review in the pull request (diff,
evidence, failure modes) — not independent approval. This is a limitation, not a claim of two-party
control.

## 11. Recovery procedures

All emergency changes require explicit maintainer authorization and a recorded restoration step.
No permanent bypass actors are authorized.

**Required-check name drift.** If a job is renamed, the required context no longer matches. Update
the ruleset with the full JSON (new context, same integration `15368`) and verify with a PR. Until
then, merges are blocked rather than silently bypassed.

**CI infrastructure unavailable.** Do not merge with missing required checks. Fix the infrastructure
or, with authorization, temporarily set the ruleset `enforcement` to `disabled`, merge the
corrective PR, then restore `active` and verify.

**Misconfigured Actions restrictions.** Inspect the failing workflow's action reference. If it is a
GitHub-owned action, the allowed-actions policy is wrong; correct the policy. If it is a verified
third-party action, stop and obtain explicit approval before adding an exception. Do not disable
SHA pinning or the allowed-actions restriction to make a run pass.

**Branch-policy lockout.** A repository administrator can edit or temporarily disable the
`main-protection` ruleset. There is no bypass actor; recovery is an audited settings change:
disable enforcement, perform the authorized merge or fix, restore enforcement, verify.

**Deployment approval problems.** Approve or cancel the pending deployment. If the reviewer account
is unavailable, an administrator must edit the environment — a real single-maintainer risk.

**Tag-policy conflict.** Do not delete or move tags to resolve a conflict. With authorization,
temporarily disable the tag ruleset, correct the tag operation, then restore the ruleset. An
immutable release's tag cannot be reused after the release is deleted.

## 12. Outstanding controls and limitations

- Publication remains disabled: `RELEASE_PUBLICATION_ENABLED` and
  `IMMUTABLE_RELEASES_CONFIRMED` are unset; there is no release or draft beyond `v0.3.0`.
- The environment approval has not been exercised by a publication-stage dispatch; the first
  authorized promotion will demonstrate it.
- Tag update/deletion protection is configured and read back, but no destructive tag test was
  performed (not required and not authorized).
- `v0.3.0` is not retroactively immutable.
- Single maintainer: no independent review; self-review is permitted.
- Repository administrators can reconfigure rulesets and environments; the controls provide
  accident resistance and auditability, not protection against the administrator account.
- Required checks execute repository workflow code; a same-repository PR can modify CI. Fork PRs
  require approval, but approved fork workflows still run PR-authored workflow code with read-only
  credentials and privileged jobs skipped. Review workflow changes as security-sensitive (§10).

## 13. Verification

Applied and verified by API read-back on 2026-11-28:

| Control | Read-back |
|---|---|
| `main-protection` | id `28310660`, active, no bypass, `protected: true`, rules `deletion`, `non_fast_forward`, `pull_request`, `required_status_checks` |
| Required checks | three contexts, integration `15368`, strict up-to-date |
| `release-tag-protection` | id `28310676`, active, no bypass, `refs/tags/v*`, update/deletion/non-fast-forward |
| `release-publication` | reviewer `downwithbgp`, self-review permitted, `main`-only policy, `can_admins_bypass: false`, no secrets/variables |
| Actions | selected, GitHub-owned only, SHA pinning required, fork approval all external, default `read` |
| Merge | merge only, update branch enabled, branch deletion on merge disabled |
| Immutable releases | `enabled: true`; `v0.3.0` reports `immutable: false` |

Functional verification uses an ordinary documentation pull request: the three required checks must
execute (non-skipped), the PR must be blocked until they pass, squash/rebase must be unavailable,
and no bypass actor may exist. The result is recorded in that pull request.

## 14. Recovery snapshot (sanitized)

Pre-change configuration:

```json
{
  "merge": {"allow_merge_commit": true, "allow_squash_merge": true,
            "allow_rebase_merge": true, "allow_update_branch": false,
            "delete_branch_on_merge": false},
  "main_protected": false,
  "rulesets": [],
  "environments": [],
  "actions": {"allowed_actions": "all", "sha_pinning_required": false,
              "default_workflow_permissions": "read",
              "can_approve_pull_request_reviews": false},
  "fork_pr_approval_policy": "first_time_contributors",
  "immutable_releases": false,
  "variables": []
}
```

Post-change configuration:

```json
{
  "merge": {"allow_merge_commit": true, "allow_squash_merge": false,
            "allow_rebase_merge": false, "allow_update_branch": true,
            "delete_branch_on_merge": false},
  "main_protected": true,
  "rulesets": [
    {"id": 28310660, "name": "main-protection", "target": "branch", "enforcement": "active"},
    {"id": 28310676, "name": "release-tag-protection", "target": "tag", "enforcement": "active"}
  ],
  "environment": {"name": "release-publication", "reviewer": "downwithbgp",
                  "prevent_self_review": false, "can_admins_bypass": false,
                  "branch_policy": "main"},
  "actions": {"allowed_actions": "selected", "github_owned_allowed": true,
              "verified_allowed": false, "sha_pinning_required": true,
              "fork_pr_approval_policy": "all_external_contributors",
              "default_workflow_permissions": "read"},
  "immutable_releases": true,
  "variables": []
}
```

Recovery operations: update a ruleset with the full desired JSON, temporarily disable enforcement,
or delete it; remove and recreate the environment; disable immutable releases with `DELETE`; restore
repository merge settings with `PATCH`. See §11.
