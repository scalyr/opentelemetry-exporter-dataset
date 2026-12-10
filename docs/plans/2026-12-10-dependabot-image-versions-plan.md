# Dependabot-managed versions for the contrib image — Implementation Plan

Spec: docs/specs/2026-12-10-dependabot-image-versions.md
Workspace: branch: DPDV-20059-dependabot-image-versions
Jira: DPDV-20059

## Progress

- [x] Task 1: Render the builder manifest from Dependabot-managed versions — `96e0273`
- [x] Task 2: Build the contrib image from upstream releases and the versions module — `aa6bf22`
- [x] Task 3: Test and publish the new image in the release workflow — `45d6959`
- [x] Task 4: Group Dependabot updates and auto-merge them — `aed7aa8`
- [x] Task 5: Document the single image and how its versions move — see the docs(readme) commit

## Tasks

### Task 1: Render the builder manifest from Dependabot-managed versions

**What**: Create the `versions/` module with builder v0.166.0 and yq v4.54.3 as `tool`
entries, and require dataset-go v0.21.32. Keep the requirement through a `//go:build tools` file
that blank-imports `github.com/scalyr/dataset-go/pkg/client`. Write `scripts/render-manifest.sh
MANIFEST OTEL_VERSION DATASET_GO_VERSION`. It prints the edited manifest on stdout and calls yq
through `$YQ` (default: `go -C <repo>/versions tool yq`). Write `scripts/render-manifest_test.sh`
in dataset-go's `_test.sh` style with fixture manifests under `scripts/testdata/`.
**Files**: `versions/go.mod`, `versions/go.sum`, `versions/tools.go`, `scripts/render-manifest.sh`,
`scripts/render-manifest_test.sh`, `scripts/testdata/*.yaml`
**Depends on**: none
**Verify**: `scripts/render-manifest_test.sh` passes. It covers spec AC 3 (dist fields, exactly
one dataset-go replace, other keys unchanged), AC 4 (no `replaces` key), AC 5 (empty or malformed
version names the argument), and AC 6 (missing file, no datasetexporter). A rerun of
`go -C versions mod tidy` leaves `go.mod` unchanged, so the dataset-go requirement survives tidy.

### Task 2: Build the contrib image from upstream releases and the versions module

**What**: Rewrite the build stage of `Dockerfile.contrib_datasetexporter_latest` per spec Design
steps 1–7. Use `golang:1.27` pinned by digest with `GOTOOLCHAIN=auto`. Read the versions from
`versions/`. Shallow-clone opentelemetry-collector-releases at the tag. Render the manifest. Run
`prepare-obi.sh`. Build with the builder from `versions/`. Ship upstream's otelcol-contrib
`config.yaml`. Update the repo `config.yaml` for 0.166: `logging` becomes `debug`, drop
`memory_ballast`, and fix what `validate` rejects. Delete `Dockerfile`, `otelcol-builder.yaml` and
`otelcol-builder.datasetexporter-latest.yaml`. Point the Makefile `docker-build` target at the
contrib Dockerfile. Read the `exporter-docker-official-run` version from `versions/go.mod`.
**Files**: `Dockerfile.contrib_datasetexporter_latest`, `config.yaml`, `Makefile`, deleted
`Dockerfile`, `otelcol-builder.yaml`, `otelcol-builder.datasetexporter-latest.yaml`
**Depends on**: Task 1
**Verify**: `docker buildx build --platform linux/amd64 --load -t dsx:test -f
Dockerfile.contrib_datasetexporter_latest .` succeeds. `docker run dsx:test components` shows
`version: 0.166.0-dev-datasetexporter-latest` and `name: dataset`, and its component list matches
the upstream manifest at v0.166.0, obi included (AC 1, 2). `go version -m` on the extracted
binary shows `github.com/scalyr/dataset-go v0.21.32` (AC 1). `validate` with the repo
`config.yaml` exits 0 (AC 8). A build with builder v0.167.0 fails at the clone step (AC 7).
`grep -rE 'DATASET_GO_SHA|CONTRIB_FORK_SHA|RELEASES_SHA'` outside `docs/` finds nothing (AC 12).

### Task 3: Test and publish the new image in the release workflow

**What**: In `release-image.yaml`, remove the GHCR build step and the `OTEL_VERSION` env. Add a
step that runs `scripts/render-manifest_test.sh` after `actions/setup-go` with
`go-version-file: versions/go.mod`. Rewrite **Test Image** to take the expected versions from
`versions/go.mod`, to check `go version -m` for dataset-go, and to run `validate` on the repo
`config.yaml`. Push the image on `main` for `push` and `schedule` events. Never push on
`pull_request` or `merge_group`. Auto-merged commits fire no `push`, so the nightly run publishes
them.
**Files**: `.github/workflows/release-image.yaml`
**Depends on**: Task 2
**Verify**: `actionlint` (via `go run github.com/rhysd/actionlint/cmd/actionlint@latest`) reports
no errors. The push condition evaluates to true only for `main` with `push` or `schedule` (AC 11),
checked by a yq assertion in `scripts/repo-config_test.sh`, created here. The PR run of
`build-and-push-image` is green on amd64 and arm64.

### Task 4: Group Dependabot updates and auto-merge them

**What**: Rewrite `.github/dependabot.yml` in dataset-go's shape. Add `github-actions`, `docker`
and `gomod` (`/versions/`) entries, each weekly with `cooldown.default-days: 7` and an `all`
group. Copy `../dataset-go/.github/workflows/auto-merge.yaml`. Extend
`scripts/repo-config_test.sh` with the AC 9, 10 and 12 checks, and run it in the pre-commit
workflow.
**Files**: `.github/dependabot.yml`, `.github/workflows/auto-merge.yaml`,
`.github/workflows/pre-commit.yaml`, `scripts/repo-config_test.sh`
**Depends on**: Task 3
**Verify**: `scripts/repo-config_test.sh` passes, and it fails when an entry loses its cooldown or
group (checked by a mutation case inside the script). `actionlint` is clean. `pre-commit run
--all-files` passes.

### Task 5: Document the single image and how its versions move

**What**: Update `README.md`. List one image. Replace the SHA and `--build-arg` section with:
versions come from `versions/go.mod`, Dependabot bumps them weekly, and they auto-merge after CI.
Say how to build against a dataset-go branch (edit the replace in `versions/go.mod`). Note the
jump from 0.106.1 to current OTel and the removed `logging`/`memory_ballast` components. Point to
the dataset-go Collector E2E workflow for end-to-end tests.
**Files**: `README.md`
**Depends on**: Task 4
**Verify**: `grep -nE '0\.106|DATASET_GO_SHA|CONTRIB_FORK_SHA|otelcol-builder' README.md` finds
nothing. Every relative link in the README resolves to an existing file.
