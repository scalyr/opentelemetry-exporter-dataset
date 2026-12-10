#!/usr/bin/env bash
#
# Tests for scripts/render-manifest.sh against the fixture manifests in
# scripts/testdata/. yq comes from $YQ (a binary path), as in the script itself.
# The last test checks versions/go.mod with `go mod tidy`, which needs Go and
# the module proxy (or a warm module cache).
#
# Usage: scripts/render-manifest_test.sh

set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="${here}/render-manifest.sh"
data="${here}/testdata"
repo="$(cd "${here}/.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT

if [[ -n "${YQ:-}" ]]; then
  yq_cmd=("${YQ}")
else
  yq_cmd=(go -C "${repo}/versions" tool yq)
fi

passed=0
failed=0

pass() {
  passed=$((passed + 1))
  echo "ok   - $1"
}
fail() {
  failed=$((failed + 1))
  echo "FAIL - $1" >&2
  if [[ -n "${2:-}" ]]; then echo "       $2" >&2; fi
}

# run ARGS... : stdout in ${out}, stderr in ${err}, status in ${rc}.
run() {
  out=$("${script}" "$@" 2>"${work}/stderr")
  rc=$?
  err=$(cat "${work}/stderr")
}

# q EXPR : evaluates a yq expression against the last ${out}.
q() {
  printf '%s\n' "${out}" | "${yq_cmd[@]}" "$1"
}

# expect_eq NAME EXPR WANT : yq EXPR on the last output prints WANT.
expect_eq() {
  local got
  got=$(q "$2" 2>&1)
  if [[ "${got}" == "$3" ]]; then pass "$1"; else fail "$1" "want '$3', got '${got}'"; fi
}

# expect_error NAME PATTERN : last run failed and stderr matches PATTERN.
expect_error() {
  if [[ "${rc}" != 0 && "${err}" =~ $2 ]]; then
    pass "$1"
  else
    fail "$1" "rc=${rc} stderr='${err}'"
  fi
}

ds_replace='github.com/scalyr/dataset-go => github.com/scalyr/dataset-go v0.21.32'

# --- happy path --------------------------------------------------------------
run "${data}/manifest.yaml" v0.166.0 v0.21.32
if [[ "${rc}" == 0 ]]; then pass "valid manifest renders"; else fail "valid manifest renders" "${err}"; fi
expect_eq "sets dist.name" '.dist.name' 'otelcol-contrib-datasetexporter-latest'
expect_eq "sets dist.version from the OTel version" '.dist.version' '0.166.0-dev-datasetexporter-latest'
expect_eq "sets dist.output_path" '.dist.output_path' './_build'
expect_eq "sets dist.description" '.dist.description' \
  'OpenTelemetry Collector Contrib with the latest dataset-go release'
expect_eq "adds no other dist keys" '.dist | keys | join(",")' \
  'module,name,description,version,output_path,build_tags'
expect_eq "appends the dataset-go replace last" '.replaces[-1]' "${ds_replace}"

# --- conformance: the rest of the manifest is unchanged ---------------------
expect_eq "output is valid YAML with one dataset-go replace" \
  '[.replaces[] | select(test("^github.com/scalyr/dataset-go "))] | length' '1'
expect_eq "keeps upstream replaces in order" '.replaces[0:2] | join(",")' \
  'go.opentelemetry.io/obi => ../../../internal/obi-src,github.com/hamba/avro/v2 => github.com/iskorotkov/avro/v2 v2.33.0'
for key in exporters receivers; do
  want=$("${yq_cmd[@]}" -o=json -I=0 ".${key}" "${data}/manifest.yaml")
  expect_eq "keeps ${key} unchanged" ".${key} | to_json(0)" "${want}"
done
expect_eq "keeps dist.module and build_tags" '.dist.module + " " + .dist.build_tags' \
  'github.com/open-telemetry/opentelemetry-collector-releases/contrib grpcnotrace'

# --- edge cases --------------------------------------------------------------
run "${data}/manifest-no-replaces.yaml" v0.166.0 v0.21.32
expect_eq "creates replaces when the manifest has none" '.replaces | join(",")' "${ds_replace}"

run "${data}/manifest-stale-dataset-replace.yaml" v0.166.0 v0.21.32
expect_eq "replaces an existing dataset-go replace instead of adding a second" \
  '.replaces | join(",")' "${ds_replace}"

run "${data}/manifest-mixed-replaces.yaml" v0.166.0 v0.21.32
expect_eq "drops every dataset-go replace and keeps the others in order" '.replaces | join(",")' \
  "example.com/a => example.com/a v1.0.0,example.com/b => example.com/b v1.0.0,github.com/scalyr/dataset-go-other => example.com/c v1.0.0,${ds_replace}"
expect_eq "ignores exporter entries without gomod" '.exporters | length' '2'

if (cd "${data}" && "${script}" manifest.yaml v0.166.0 v0.21.32 >/dev/null 2>"${work}/stderr"); then
  pass "accepts a manifest path relative to the caller's directory"
else
  fail "accepts a manifest path relative to the caller's directory" "$(cat "${work}/stderr")"
fi

run "${data}/manifest.yaml" v1.2.3 v10.20.30
expect_eq "accepts multi-digit version parts" '.dist.version + " " + .replaces[-1]' \
  '1.2.3-dev-datasetexporter-latest github.com/scalyr/dataset-go => github.com/scalyr/dataset-go v10.20.30'

# --- sad path ----------------------------------------------------------------
run "${data}/manifest.yaml" "" v0.21.32
expect_error "rejects an empty OTel version" "OTEL_VERSION"
run "${data}/manifest.yaml" 0.166.0 v0.21.32
expect_error "rejects an OTel version without the v prefix" "OTEL_VERSION '0.166.0'"
run "${data}/manifest.yaml" v0.166.0-rc1 v0.21.32
expect_error "rejects a pre-release OTel version" "OTEL_VERSION 'v0.166.0-rc1'"
run "${data}/manifest.yaml" v0.166.0 ""
expect_error "rejects an empty dataset-go version" "DATASET_GO_VERSION"
run "${data}/manifest.yaml" v0.166.0 v0.21.32-rc1
expect_error "rejects a pre-release dataset-go version" "DATASET_GO_VERSION 'v0.21.32-rc1'"
run "${data}/manifest.yaml" v0.166.0
expect_error "rejects a missing argument with usage" "usage:"
run "${work}/does-not-exist.yaml" v0.166.0 v0.21.32
expect_error "rejects a missing manifest" "cannot read"
run "${data}" v0.166.0 v0.21.32
expect_error "rejects a directory as the manifest" "cannot read manifest"
if [[ "$(id -u)" != 0 ]]; then
  cp "${data}/manifest.yaml" "${work}/unreadable.yaml"
  chmod 000 "${work}/unreadable.yaml"
  run "${work}/unreadable.yaml" v0.166.0 v0.21.32
  expect_error "rejects an unreadable manifest" "cannot read manifest"
fi
# Generated here: pre-commit's check-yaml rejects multi-document files.
cat "${data}/manifest.yaml" >"${work}/multi-doc.yaml"
printf -- '---\nexporters: []\n' >>"${work}/multi-doc.yaml"
run "${work}/multi-doc.yaml" v0.166.0 v0.21.32
expect_error "rejects a multi-document manifest" "single YAML document"
run "${data}/manifest-no-datasetexporter.yaml" v0.166.0 v0.21.32
expect_error "rejects a manifest without the datasetexporter" "no datasetexporter"
printf 'dist: [unclosed\n' >"${work}/broken.yaml"
run "${work}/broken.yaml" v0.166.0 v0.21.32
expect_error "rejects a manifest that is not YAML" "cannot parse"

# --- seam: Dependabot's `go mod tidy` keeps the dataset-go requirement -------
if GOFLAGS='' go -C "${repo}/versions" mod tidy -diff >"${work}/tidy" 2>&1; then
  pass "versions/go.mod is tidy, so tidy keeps the dataset-go requirement"
else
  fail "versions/go.mod is tidy, so tidy keeps the dataset-go requirement" "$(cat "${work}/tidy")"
fi
if grep -q '^require github.com/scalyr/dataset-go v' "${repo}/versions/go.mod" \
  || grep -qE '^\s+github.com/scalyr/dataset-go v[0-9.]+$' "${repo}/versions/go.mod"; then
  pass "versions/go.mod requires dataset-go directly"
else
  fail "versions/go.mod requires dataset-go directly" "$(cat "${repo}/versions/go.mod")"
fi

echo "${passed} passed, ${failed} failed"
[[ "${failed}" == 0 ]]
