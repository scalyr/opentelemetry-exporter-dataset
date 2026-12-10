# DataSet OpenTelemetry Collector Docker Images

[![TruffleHog Secrets Scan](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/secrets-scanner.yaml/badge.svg)](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/secrets-scanner.yaml)
[![Release Image](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/release-image.yaml/badge.svg)](https://github.com/scalyr/opentelemetry-exporter-dataset/actions/workflows/release-image.yaml)
[![Docker Pulls](https://img.shields.io/docker/pulls/scalyr/opentelemetry-collector-contrib)](https://hub.docker.com/r/scalyr/opentelemetry-collector-contrib/tags)

This repository builds and publishes Docker images of an OpenTelemetry Collector with the
[DataSet exporter](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/exporter/datasetexporter).

Testing moved elsewhere:

* The exporter's unit tests live in
  [opentelemetry-collector-contrib](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/exporter/datasetexporter).
* The end-to-end test of a collector built from any contrib branch, SHA or PR together with any
  [dataset-go](https://github.com/scalyr/dataset-go) branch is dataset-go's `Collector E2E` workflow
  (`make test-collector-e2e` there), which covers delivery and outage recovery for file and OTLP input.
* dataset-go has its own benchmarks and stress tests.

## Images

Both images are built for `amd64` and `arm64` by the [Release Image](.github/workflows/release-image.yaml)
workflow, nightly and on every pull request. They are pushed only from `main`.

1. [Dockerfile](Dockerfile): the DataSet exporter and a few basic components
   ([otelcol-builder.yaml](otelcol-builder.yaml)), published to
   [GitHub](https://github.com/scalyr/opentelemetry-exporter-dataset/pkgs/container/opentelemetry-exporter-dataset).
2. [Dockerfile.contrib_datasetexporter_latest](Dockerfile.contrib_datasetexporter_latest): the
   `datasetexporter-latest` branch of [our fork](https://github.com/scalyr/opentelemetry-collector-contrib/)
   with all upstream contrib components ([otelcol-builder.datasetexporter-latest.yaml](otelcol-builder.datasetexporter-latest.yaml)),
   published to [Docker Hub](https://hub.docker.com/r/scalyr/opentelemetry-collector-contrib/tags). It is a
   drop-in replacement for `otel/opentelemetry-collector-contrib`, e.g. in the upstream Helm chart.

The sources are fetched at build time at the commits given by build arguments:

| Build argument     | Source                                                                            |
| ------------------ | --------------------------------------------------------------------------------- |
| `DATASET_GO_SHA`   | [scalyr/dataset-go](https://github.com/scalyr/dataset-go)                         |
| `CONTRIB_FORK_SHA` | [scalyr/opentelemetry-collector-contrib](https://github.com/scalyr/opentelemetry-collector-contrib) |
| `RELEASES_SHA`     | the default collector config from [opentelemetry-collector-releases](https://github.com/open-telemetry/opentelemetry-collector-releases) (second image only) |

Nothing bumps these SHAs automatically: the images keep these commits until someone changes the
defaults in both Dockerfiles (use full 40-character SHAs, e.g. the tip of `datasetexporter-latest`
from `git ls-remote https://github.com/scalyr/opentelemetry-collector-contrib datasetexporter-latest`).
For a one-off build pass `--build-arg`, e.g. `docker build --build-arg DATASET_GO_SHA=<full sha> .`.
The collector version is pinned in the `otelcol-builder*.yaml` files, the Dockerfiles and
`OTEL_VERSION` in the release workflow.

## Run

1. Edit [config.yaml](config.yaml); the exporter options are documented in its
   [README](https://github.com/open-telemetry/opentelemetry-collector-contrib/blob/main/exporter/datasetexporter/README.md).
2. Run one of:
   * `make exporter-docker-build` and `DATASET_URL=https://app.scalyr.com/ DATASET_API_KEY=FOO make exporter-docker-run`
     for the image built from this repository,
   * `DATASET_URL=https://app.scalyr.com/ DATASET_API_KEY=FOO make exporter-docker-official-run` for the
     official `otel/opentelemetry-collector-contrib` image.
3. Send sample data over OTLP (needs `curl`, and GNU `date` on macOS: `brew install coreutils`):
   * `make push-logs MSG="nejneobhospodarovavatelnejsi"`, then search for that word in
     [DataSet](https://app.scalyr.com/events?filter=nejneobhospodarovavatelnejsi),
   * `make push-linked-trace-with-logs` for a trace with linked logs.

See [docs/INSTRUCTIONS.md](docs/INSTRUCTIONS.md) for building a collector without Docker, and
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
