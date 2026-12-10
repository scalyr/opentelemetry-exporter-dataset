# Dependabot-managed versions for the contrib image

Jira: [DPDV-20059](https://sentinelone.atlassian.net/browse/DPDV-20059) (related, not fixed by this change)
Date: 2026-12-10
Status: Approved
Last reviewed: 2026-12-10

## Problem

The repo builds and publishes `scalyr/opentelemetry-collector-contrib:datasetexporter-latest`.
People still pull it (11.5k pulls, last pull 2026-12-10). It has not been pushed since 2024-08.
Every version in it is pinned by hand, and Dependabot cannot read the files that pin them:

| What | Pinned at | Latest | Where |
| --- | --- | --- | --- |
| Go | 1.21 | 1.27 | `FROM golang:1.21` (Dependabot `docker` already proposes bumps, e.g. #107) |
| OTel collector | 0.106.1 | 0.166.0 | builder YAMLs, `go install …/builder@v0.106.1`, `OTEL_VERSION`, Makefile |
| dataset-go | a 2024 SHA | v0.21.32 | `DATASET_GO_SHA` |
| datasetexporter | fork SHA `5f4d198` | upstream contrib | `CONTRIB_FORK_SHA` |

The fork's `datasetexporter-latest` and `main` branches point at the same 2024 commit. The fork
adds nothing over upstream contrib. The basic `Dockerfile` builds an image that CI never pushes.

[DPDV-20059](https://sentinelone.atlassian.net/browse/DPDV-20059) (a bytes attribute panics the
exporter) is still present in upstream contrib v0.166.0 and `main`. This change does not fix it.
The fix belongs in upstream contrib. After this change, an upstream release with the fix reaches
the image through Dependabot with no manual step.

## Approach

- Keep only `Dockerfile.contrib_datasetexporter_latest`. Delete `Dockerfile` and both builder
  YAMLs.
- Build the image from the upstream otelcol-contrib distribution at the OTel release tag. Replace
  `github.com/scalyr/dataset-go` with its newest release.
- A small Go module, `versions/`, holds the OTel and dataset-go versions. Dependabot `gomod`
  bumps it. The Dockerfile reads the versions from it.
- Copy the Dependabot setup from dataset-go: weekly, one group per entry, a 7-day cooldown, and
  auto-merge after the required checks pass.

## Design

```mermaid
flowchart LR
  DB[Dependabot] -->|gomod| V[versions/go.mod]
  DB -->|docker| G[golang base image]
  V -->|builder version = OTel tag| R[releases repo @ tag]
  V -->|dataset-go version| M
  R -->|otelcol-contrib manifest| M[render-manifest.sh]
  R -->|prepare-obi.sh| O[internal/obi-src]
  M --> B[builder]
  O --> B
  G --> B
  B --> I[image: scratch + otelcol-contrib]
```

### `versions/` module

`versions/go.mod` declares two tools and one requirement:

- `tool go.opentelemetry.io/collector/cmd/builder`. Its version selects the OTel release.
- `tool github.com/mikefarah/yq/v4`. It edits the manifest.
- `require github.com/scalyr/dataset-go`. `versions/tools.go` (`//go:build tools`) blank-imports
  `github.com/scalyr/dataset-go/pkg/client`. Without the import, `go mod tidy` would drop the
  requirement, and Dependabot runs `go mod tidy`.

The builder and the releases repository are tagged together, so the builder version is also the
releases tag. The builder is published a little before the tag: v0.167.0 is on the module proxy
today, and the releases repo has only v0.167.0 nightlies. The 7-day cooldown covers that gap.

### Build stage

1. Use `golang:1.27` pinned by digest. Set `GOTOOLCHAIN=auto` as dataset-go CI does. Then a
   contrib release that needs a newer Go does not wait for the base-image bump.
2. Read `OTEL_VERSION` and `DATASET_GO_VERSION` with `go -C versions list -m -f '{{.Version}}' …`.
3. Shallow-clone `open-telemetry/opentelemetry-collector-releases` at `OTEL_VERSION`.
4. Run `scripts/render-manifest.sh` on `distributions/otelcol-contrib/manifest.yaml`. It sets
   `dist.name` to `otelcol-contrib-datasetexporter-latest` and `dist.version` to
   `<otel>-dev-datasetexporter-latest`, the same naming as today. It adds
   `github.com/scalyr/dataset-go => github.com/scalyr/dataset-go <version>` to `replaces`. It keeps
   all other fields, including upstream's replaces and `build_tags`.
5. Run the releases repo's own `scripts/prepare-obi.sh otelcol-contrib`. Upstream's manifest
   replaces `go.opentelemetry.io/obi` with a local path that this script fills.
6. Run the builder from `versions/` (`go -C versions tool -n builder`) in
   `distributions/otelcol-contrib`, so that the relative obi path resolves.
7. Copy the binary and upstream's `distributions/otelcol-contrib/config.yaml` into the scratch
   runtime stage. Today the image uses the plain `otelcol` config. The contrib config matches the
   upstream image this one replaces.

**Discarded alternative:** take only the upstream manifest and drop the obi component. That is
simpler, but the image would no longer be a drop-in replacement for `otelcol-contrib`.

### `render-manifest.sh`

Usage: `render-manifest.sh MANIFEST OTEL_VERSION DATASET_GO_VERSION`. It reads the file and writes
YAML to stdout. It does no network I/O, so tests run on fixtures. It calls yq through `$YQ`, which
defaults to `go -C <repo>/versions tool yq`.

### CI, Dependabot, docs

- `dependabot.yml`: entries for `github-actions`, `docker` and `gomod /versions/`. Each entry has
  `cooldown: default-days: 7` and an `all` group, as in dataset-go.
- `auto-merge.yaml`: a copy of dataset-go's. Branch protection already requires
  `build-and-push-image` and `pre-commit` (strict) plus one approval.
- `release-image.yaml`:
  - Drop the GHCR step and `OTEL_VERSION`.
  - Run the `render-manifest.sh` tests.
  - Extend **Test Image**: check the dist version, check the dataset-go version in the binary
    (`go version -m`), and run `validate` on the repo `config.yaml`.
  - Push on `main` for `schedule` too. Auto-merge uses `GITHUB_TOKEN`, so its merge commit fires
    no `push` event. Without this change, an auto-merged bump would never be published.
- `config.yaml`: 0.166 removed the `logging` exporter and the `memory_ballast` extension. Replace
  `logging` with `debug` and drop `memory_ballast`. Fix any datasetexporter option that `validate`
  rejects.
- Makefile and README: point at the one image, and take the OTel version from `versions/go.mod`.

## Acceptance Criteria

1. When `versions/go.mod` pins builder `vX.Y.Z` and dataset-go `vA.B.C`, the image built from
   `Dockerfile.contrib_datasetexporter_latest` shall report `version: X.Y.Z-dev-datasetexporter-latest`
   in `components` output, list `name: dataset` among exporters, and contain
   `github.com/scalyr/dataset-go vA.B.C` in `go version -m` output of `/otelcol-contrib`.
2. The image shall contain every component listed in upstream's otelcol-contrib manifest at tag
   `vX.Y.Z`, obi included.
3. When `render-manifest.sh` gets a valid manifest and versions, it shall print YAML in which
   `dist.name`, `dist.version` and `dist.output_path` have the values above, `replaces` contains
   exactly one `github.com/scalyr/dataset-go` entry, and every other key and replace is unchanged.
4. If the input manifest has no `replaces` key, then `render-manifest.sh` shall create it with
   only the dataset-go entry.
5. If a version argument is empty or does not match `^v[0-9]+\.[0-9]+\.[0-9]+$`, then
   `render-manifest.sh` shall exit non-zero and print an error that names the argument.
6. If the manifest has no `datasetexporter` component or is missing or unreadable, then
   `render-manifest.sh` shall exit non-zero with an error that says why.
7. If the releases repo has no tag `OTEL_VERSION`, then the Docker build shall fail at the clone
   step.
8. When the repo `config.yaml` is given to the built image's `validate` command, the command shall
   exit 0.
9. `.github/dependabot.yml` shall define `github-actions`, `docker` and `gomod` (directory
   `/versions/`) entries, each with `cooldown.default-days: 7` and a group `all` with patterns `["*"]`.
10. When a Dependabot PR targets `main`, the auto-merge workflow shall approve it and enable
    squash auto-merge. It shall do nothing for PRs by any other author.
11. While on `main`, the release workflow shall push the image on both `push` and `schedule`
    events, and never on `pull_request` or `merge_group`.
12. The repo shall no longer contain `Dockerfile`, `otelcol-builder.yaml`,
    `otelcol-builder.datasetexporter-latest.yaml`, or the build args `DATASET_GO_SHA`,
    `CONTRIB_FORK_SHA` and `RELEASES_SHA`.

## Out of Scope

- Fixing [DPDV-20059](https://sentinelone.atlassian.net/browse/DPDV-20059). That is an upstream
  contrib PR.
- Publishing a GHCR image, or keeping the slim image.
- Updating `docs/INSTRUCTIONS.md`, a general guide with 0.77-era examples. It is not tied to these
  images.
- Pinning the GitHub Actions in workflows by SHA. Dependabot keeps updating them by tag.

## Risks & Open Questions

- **Upstream build steps change** (Needs no spike). Upstream can add another preparation script
  like `prepare-obi.sh`. The Dependabot PR's build then fails and is not merged. Someone fixes the
  Dockerfile by hand. That is the failure mode we want.
- **dataset-go replace is far ahead of contrib** (Resolved by test). Contrib v0.166.0 requires
  dataset-go v0.21.1. The replace pins v0.21.32. Within v0.21 the API is meant to be compatible.
  The build is the test. If it breaks, the Dependabot PR fails and does not merge.
- **The image jumps from 0.106.1 to 0.166.0** (Accepted). Users of `datasetexporter-latest` get 60
  collector releases at once, including removed components (`logging`, `memory_ballast`). The tag
  name already promises "latest". The README will say so.
- **Auto-merge publishes without a human look** (Accepted). Required checks run, the image is
  smoke-tested, and the cooldown gives a week for a bad release to be pulled. No feature flag:
  the change is a build pipeline, and a revert restores the old pipeline.
- **Builder ahead of releases tag** (Resolved). The cooldown covers it, and a missing tag fails the
  build (AC 7).
- **Build time** (Accepted). The full contrib build takes a long time for two platforms. The
  current job already builds that, with a 60-minute timeout and the GHA cache.

## Testing

- `scripts/render-manifest_test.sh` covers AC 3–6 with fixture manifests. It runs in CI and needs
  only Go (for yq). Categories: happy (AC 3), sad (AC 5, 6), edge (AC 4, upstream replaces kept),
  conformance (output is valid YAML and has exactly one dataset-go replace).
- Docker build (seam: versions → manifest → builder → binary) for AC 1, 2, 7 and 8: run locally
  for amd64, and in CI for amd64 and arm64. AC 7 is a manual check: point `versions/go.mod`
  at builder v0.167.0, which has no releases tag yet, and confirm that the clone step fails.
- Config checks (conformance) for AC 9–12: yq/grep assertions in the test script, plus
  `pre-commit` `check-yaml`.
