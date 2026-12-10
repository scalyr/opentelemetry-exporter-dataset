# Decision log: Dependabot-managed versions for the contrib image

Ticket: [DPDV-20059](https://sentinelone.atlassian.net/browse/DPDV-20059) (related). The setup itself is described in [README.md](../../README.md#image).

## D1 — 2026-12-10 — Task 2: Build the contrib image from upstream releases and the versions module

**Status**: Accepted
**Decision**: Retry the OTel builder up to three times inside the build, with the Go module cache mounted, and check afterwards that the binary exists.
**Reason**: proxy.golang.org dropped HTTP/2 streams (`stream error ... INTERNAL_ERROR`) in two consecutive local builds of the ~250-component distribution; the cache mount makes each retry fetch only what is still missing.
**Alternatives considered**: `GODEBUG=http2client=0` (only works around one symptom) and splitting generate/tidy/compile into separate retried steps (more moving parts for the same effect).

## D2 — 2026-12-10 — Task 2: Build the contrib image from upstream releases and the versions module

**Status**: Accepted
**Decision**: Build with `GOTOOLCHAIN=local` instead of the spec's `GOTOOLCHAIN=auto`.
**Reason**: Security review: with `auto`, any module in the generated collector go.mod can make the build download and use a different compiler than the digest-pinned image; the user chose a loud failure until Dependabot bumps the golang image.
**Alternatives considered**: `auto` as in dataset-go's CI, which never publishes a binary.

## D3 — 2026-12-10 — Task 2: Build the contrib image from upstream releases and the versions module

**Status**: Accepted
**Decision**: Auto-merge every Dependabot group, including `versions/go.mod`, although the build clones opentelemetry-collector-releases by tag and runs its `prepare-obi.sh`.
**Reason**: The user accepted that a moved tag or a compromised upstream release would reach the published image without review, mitigated by the 7-day cooldown and the image smoke tests; pinning the releases commit would need a manual bump per OTel release, which is what this change removes.
**Alternatives considered**: Human review for `versions/go.mod` bumps only (recommended by the security review), or no auto-merge.

## D4 — 2026-12-10 — Task 2: Build the contrib image from upstream releases and the versions module

**Status**: Accepted
**Decision**: Accept that the generated collector module has no committed go.sum and that the obi tarball is checked only against the SHA256SUMS of the same GitHub release.
**Reason**: Both are how upstream builds the official otelcol-contrib image; integrity of Go modules rests on sum.golang.org, so `GOFLAGS`, `GONOSUMDB`, `GOSUMDB` and `GOPROXY` must stay unset in the Dockerfile.
**Alternatives considered**: Committing a go.sum for the generated module or pinning the obi tarball hash in-repo, both of which Dependabot cannot keep current.

## D5 — 2026-12-10 — Task 4: Group Dependabot updates and auto-merge them

**Status**: Accepted
**Decision**: Auto-merge only when both the PR author and the event actor are `dependabot[bot]`, unlike the dataset-go workflow this was copied from.
**Reason**: Security review: the author stays `dependabot[bot]` when a human with write access pushes to the Dependabot branch, so an author-only check auto-approves and merges that human's commits without review.
**Alternatives considered**: Checking that every commit is a verified Dependabot commit (stronger, but more code than the actor check needs).

## D6 — 2026-12-10 — Task 4: Group Dependabot updates and auto-merge them

**Status**: Superseded by D9
**Decision**: Run the three Dependabot entries on different weekdays (gomod Monday, docker Tuesday, github-actions Wednesday).
**Reason**: Branch protection requires branches to be up to date and auto-merge does not update them, so of three group PRs opened together only the first would merge; a day apart, each opens on top of the previous merge.
**Alternatives considered**: Turning off "require branches to be up to date" (a repository-settings change for the owner), or a workflow that updates the branches (GITHUB_TOKEN updates trigger no CI, so it would need an App token).

## D7 — 2026-12-10 — Task 4: Group Dependabot updates and auto-merge them

**Status**: Accepted
**Decision**: When anyone other than Dependabot pushes to a Dependabot PR, the workflow disables auto-merge and dismisses its own earlier approval.
**Reason**: Review of D5: skipping the job does not undo an approval and armed auto-merge from an earlier run, and main does not dismiss stale approvals, so the human's commits would still merge unreviewed.
**Alternatives considered**: Relying only on the branch-protection setting "Dismiss stale pull request approvals" (recommended in the README as well, but a setting can be turned off without a code change).

## D8 — 2026-12-10 — Task 4: Group Dependabot updates and auto-merge them

**Status**: Accepted
**Decision**: Approve and enable auto-merge only when `github.triggering_actor` is also `dependabot[bot]`, and pin both to the event's head commit (`commit_id`, `--match-head-commit`).
**Reason**: Security review of D7: re-running an old Dependabot run keeps `github.actor` as Dependabot, and a run in flight during a human push acts on the live PR, so either could approve the human's commits.
**Alternatives considered**: Requiring every commit on the PR to be a verified Dependabot commit (also sound, more code).

## D9 — 2026-12-10 — Task 4: Group Dependabot updates and auto-merge them

**Status**: Accepted (supersedes D6)
**Decision**: Run all Dependabot entries on the default weekly schedule, and rely on main's merge queue instead of "Require branches to be up to date", which is now off in this repository and in dataset-go.
**Reason**: D6 missed that main has a merge queue: auto-merge enqueues the PR and the queue tests it on top of main and the PRs ahead of it, so PRs opened together need no rebasing and the staggering solved nothing.
**Alternatives considered**: Keeping the staggered days (harmless, but it documented a stall that does not happen).
