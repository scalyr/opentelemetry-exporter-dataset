# Decision log: Dependabot-managed versions for the contrib image

Spec: [docs/specs/2026-12-10-dependabot-image-versions.md](../specs/2026-12-10-dependabot-image-versions.md)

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
