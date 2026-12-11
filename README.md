# DataSet OpenTelemetry Collector Docker Image

[![TruffleHog Secrets Scan](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/secrets-scanner.yaml/badge.svg)](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/secrets-scanner.yaml)
[![Release Image](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/release-image.yaml/badge.svg)](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/release-image.yaml)
[![Docker Pulls](https://img.shields.io/docker/pulls/scalyr/opentelemetry-collector-contrib)](https://hub.docker.com/r/scalyr/opentelemetry-collector-contrib/tags)

This repository builds and publishes a Docker image of an OpenTelemetry Collector with the
[DataSet exporter](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/exporter/datasetexporter).

Testing moved elsewhere:

* The exporter's unit tests live in
  [opentelemetry-collector-contrib](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/exporter/datasetexporter).
* The end-to-end test of a collector built from any contrib branch, SHA or PR together with any
  [dataset-go](https://github.com/scalyr/dataset-go) branch is dataset-go's `Collector E2E` workflow
  (`make test-collector-e2e` there), which covers delivery and outage recovery for file and OTLP input.
* dataset-go has its own benchmarks and stress tests.

## Image

The [Dockerfile](Dockerfile) builds upstream's
[otelcol-contrib distribution](https://github.com/open-telemetry/opentelemetry-collector-releases/tree/main/distributions/otelcol-contrib)
with the latest [dataset-go](https://github.com/scalyr/dataset-go) release swapped in, and publishes it to
[Docker Hub](https://hub.docker.com/r/scalyr/opentelemetry-collector-contrib/tags) as
`scalyr/opentelemetry-collector-contrib:datasetexporter-latest`. It has the same components and default
config as `otel/opentelemetry-collector-contrib`, so it is a drop-in replacement, e.g. in the upstream Helm
chart.

The [Release Image](.github/workflows/release-image.yaml) workflow builds it for `amd64` and `arm64` on
every pull request and nightly, smoke-tests the `amd64` build (version, dataset-go version, configs),
and pushes the multi-platform image from `main` (on push, nightly, or when run by hand).

### Versions

Nothing in the image is pinned by hand. It comes from `versions/go.mod` and the `golang` base image,
both bumped by [Dependabot](.github/dependabot.yml), which also bumps the CI's GitHub Actions:

| What | Where |
| --- | --- |
| OTel collector release (the version of `go.opentelemetry.io/collector/cmd/builder`, which is also the [releases](https://github.com/open-telemetry/opentelemetry-collector-releases) tag that is built) | [versions/go.mod](versions/go.mod) |
| dataset-go | [versions/go.mod](versions/go.mod) |
| yq (renders the build manifest; not in the image) | [versions/go.mod](versions/go.mod) |
| Go | the `golang` image in the Dockerfile |
| GitHub Actions (CI only) | `.github/workflows/` |

Each week Dependabot opens one grouped PR for `versions/go.mod`, one for the Dockerfile and one for the
workflows, once a release is 7 days old. [Auto-merge](.github/workflows/auto-merge.yaml) puts each PR
in the merge queue, which merges it when the required checks pass on top of `main`; the nightly run then
publishes it. The build uses only the Go in the base image (`GOTOOLCHAIN=local`), so a
collector release that needs a newer Go fails until the `golang` bump lands. Decisions and accepted risks
are in [docs/adr/dependabot-image-versions.md](docs/adr/dependabot-image-versions.md).

Auto-merge relies on these settings:

* Branch protection on `main`:
  * required status checks `build-and-push-image` and `pre-commit`, the job names in
    [release-image.yaml](.github/workflows/release-image.yaml) and
    [pre-commit.yaml](.github/workflows/pre-commit.yaml) (without a required check, a PR merges as soon as
    it is approved),
  * a merge queue, which tests each PR on the latest `main` (so "Require branches to be up to date" is
    not needed, and is off); the required workflows therefore also run on `merge_group`,
  * one required approval, with stale approvals dismissed when new commits are pushed (the workflow
    also withdraws its own approval and auto-merge when anyone but Dependabot pushes to the PR).
* Repository settings: "Allow auto-merge", "Allow squash merging", and "Allow GitHub Actions to create
  and approve pull requests".

A Dependabot PR that someone else pushes to, including with "Update branch", is not auto-merged;
approve and merge it by hand.

**Temporarily frozen ([DPDV-20517](https://sentinelone.atlassian.net/browse/DPDV-20517)):** while HashiCorp
investigates its CI compromise
([HCSEC-2026-64](https://discuss.hashicorp.com/t/hcsec-2026-64-security-update-regarding-hashicorp-ci-systems-updated-december-9-2026/78844)),
Dependabot does not update the OTel collector release or any `github.com/hashicorp/*` module in
`versions/go.mod`, so the image stays at collector 0.166.0. dataset-go, Go and the GitHub Actions are still
updated. Revert the commit that added this once the investigation is closed.

To try other versions, change them in `versions/go.mod`, then run `make exporter-docker-build`:

```bash
go -C versions get github.com/scalyr/dataset-go@<vX.Y.Z>
go -C versions get -tool go.opentelemetry.io/collector/cmd/builder@<vX.Y.Z>
```

Both must be release versions (`vX.Y.Z`); the build rejects branches and pseudo-versions. For a dataset-go
branch or a contrib change, use dataset-go's `Collector E2E` workflow instead.

When the image moved to upstream otelcol-contrib (December 2026), it jumped from collector 0.106.1 to
0.166.0. Configs written for 0.106.1 may need changes: the `logging` exporter and the `memory_ballast`
extension no longer exist (use `debug`, and drop the ballast), and the DataSet exporter requires
`buffer.purge_older_than` to be at least 3 times `buffer.max_lifetime`.

## Run

1. Edit [config.yaml](config.yaml); the exporter options are documented in its
   [README](https://github.com/open-telemetry/opentelemetry-collector-contrib/blob/main/exporter/datasetexporter/README.md).
2. Run one of:
   * `make exporter-docker-build` and `DATASET_URL=https://app.scalyr.com/ DATASET_API_KEY=FOO make exporter-docker-run`
     for the image built from this repository,
   * `DATASET_URL=https://app.scalyr.com/ DATASET_API_KEY=FOO make exporter-docker-official-run` for the
     official `otel/opentelemetry-collector-contrib` image at the same collector version.
3. Send sample data over OTLP (needs `curl`, and GNU `date` on macOS: `brew install coreutils`):
   * `make push-logs MSG="nejneobhospodarovavatelnejsi"`, then search for that word in
     [DataSet](https://app.scalyr.com/events?filter=nejneobhospodarovavatelnejsi),
   * `make push-linked-trace-with-logs` for a trace with linked logs.

[docs/INSTRUCTIONS.md](docs/INSTRUCTIONS.md) is a general, older guide. See
[playbooks-runbooks](playbooks-runbooks) for troubleshooting.

## Security

For information on how to report security vulnerabilities, please see [SECURITY.md](SECURITY.md).

## Copyright, License, and Contributors Agreement

Copyright 2023 SentinelOne, Inc.

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this work except in
compliance with the License. You may obtain a copy of the License in the [LICENSE](LICENSE.txt) file, or at:

[http://www.apache.org/licenses/LICENSE-2.0](http://www.apache.org/licenses/LICENSE-2.0)

By contributing you agree that these contributions are your own (or approved by your employer) and you
grant a full, complete, irrevocable copyright license to all users and developers of the project,
present and future, pursuant to the license of the project.
