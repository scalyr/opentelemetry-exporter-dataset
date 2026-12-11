#!/usr/bin/env bash
#
# Prints the builder manifest for the contrib image: upstream's otelcol-contrib
# manifest with our dist name/version and github.com/scalyr/dataset-go replaced
# by DATASET_GO_VERSION. Everything else (components, build_tags, upstream's
# own replaces) is kept, so the image stays a drop-in for otelcol-contrib.
#
# Usage: scripts/render-manifest.sh MANIFEST OTEL_VERSION DATASET_GO_VERSION
#
# Environment:
#   YQ   path of a yq v4 binary (default: the yq pinned in versions/go.mod)

set -euo pipefail

die() {
  echo "ERROR: $*" >&2
  exit 1
}

if [[ $# -ne 3 ]]; then
  echo "usage: $0 MANIFEST OTEL_VERSION DATASET_GO_VERSION" >&2
  exit 2
fi
manifest=$1 otel_version=$2 dataset_go_version=$3

semver='^v[0-9]+\.[0-9]+\.[0-9]+$'
[[ "${otel_version}" =~ ${semver} ]] \
  || die "OTEL_VERSION '${otel_version}' is not a release version vX.Y.Z"
[[ "${dataset_go_version}" =~ ${semver} ]] \
  || die "DATASET_GO_VERSION '${dataset_go_version}' is not a release version vX.Y.Z"
[[ -f "${manifest}" && -r "${manifest}" ]] || die "cannot read manifest ${manifest}"
# Absolute, because the default yq runs from versions/ (go -C).
manifest="$(cd "$(dirname "${manifest}")" && pwd)/$(basename "${manifest}")"

if [[ -n "${YQ:-}" ]]; then
  yq=("${YQ}")
else
  yq=(go -C "$(cd "$(dirname "$0")/.." && pwd)/versions" tool yq)
fi

err=$(mktemp)
trap 'rm -f "${err}"' EXIT

count=$("${yq[@]}" \
  '[.exporters[]?.gomod | select(type == "!!str" and test("/exporter/datasetexporter "))] | length' \
  "${manifest}" 2>"${err}") || die "cannot parse manifest ${manifest}: $(cat "${err}")"
[[ "${count}" =~ ^[0-9]+$ ]] || die "manifest ${manifest} must be a single YAML document"
[[ "${count}" -ge 1 ]] || die "manifest ${manifest} has no datasetexporter"

DIST_VERSION="${otel_version#v}-dev-datasetexporter-latest" \
DATASET_GO_REPLACE="github.com/scalyr/dataset-go => github.com/scalyr/dataset-go ${dataset_go_version}" \
  "${yq[@]}" '
    .dist.name = "otelcol-contrib-datasetexporter-latest" |
    .dist.description = "OpenTelemetry Collector Contrib with the latest dataset-go release" |
    .dist.version = strenv(DIST_VERSION) |
    .dist.output_path = "./_build" |
    .replaces = ((.replaces // [])
        | map(select((type == "!!str" and test("^github\\.com/scalyr/dataset-go ")) | not)))
      + [strenv(DATASET_GO_REPLACE)]
  ' "${manifest}" 2>"${err}" || die "cannot render manifest ${manifest}: $(cat "${err}")"
