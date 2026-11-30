#!/usr/bin/env bash
#
# Tests for scripts/sync-versions.sh, against fixture repos (REPO_ROOT and the
# file-list variables). The script runs the real `uv lock` on fixture projects
# without dependencies, so no package index is needed; without uv the tests
# are skipped, except on CI.
#
# Usage: scripts/sync-versions_test.sh

set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "${scripts_dir}/.." && pwd)"
script="${scripts_dir}/sync-versions.sh"
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT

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

if ! command -v uv >/dev/null; then
  if [[ -n "${CI:-}" ]]; then
    fail "uv is installed" "required on CI"
  else
    echo "skip - uv not installed"
  fi
  echo
  echo "${passed} passed, ${failed} failed"
  [[ "${failed}" == 0 ]]
  exit
fi

DIGEST="sha256:0000000000000000000000000000000000000000000000000000000000000000"

# new_repo NAME PY_IMAGE_A PY_IMAGE_B GO_IMAGE FILES_PYTHON FILES_GO : a fixture
# repo whose Dockerfiles use the given images and whose projects (".", "app")
# and .go-version name FILES_PYTHON / FILES_GO. Prints its path.
new_repo() {
  local dir="${work}/$1" project
  mkdir -p "${dir}/app" "${dir}/tool"
  printf 'FROM ghcr.io/astral-sh/uv:0.13.10@%s AS uv\n\nFROM python:%s@%s\nCOPY --from=uv /uv /bin/uv\n' \
    "${DIGEST}" "$2" "${DIGEST}" >"${dir}/app/Dockerfile"
  printf 'FROM python:%s@%s\n' "$3" "${DIGEST}" >"${dir}/tool/Dockerfile"
  printf 'FROM --platform=$BUILDPLATFORM golang:%s@%s AS builder\nFROM debian:13-slim@%s\n' \
    "$4" "${DIGEST}" "${DIGEST}" >"${dir}/Dockerfile"
  for project in . app; do
    printf '[project]\nname = "fixture-%s"\nversion = "0"\nrequires-python = ">=%s"\ndependencies = []\n\n[tool.uv]\npackage = false\n' \
      "${project//./root}" "$5" >"${dir}/${project}/pyproject.toml"
    echo "$5" >"${dir}/${project}/.python-version"
    (cd "${dir}/${project}" && uv lock --quiet)
  done
  echo "$6" >"${dir}/.go-version"
  echo "${dir}"
}

# run REPO [ARGS...] : stdout+stderr in ${out}, status in ${rc}.
run() {
  local repo="$1"
  shift
  out=$(REPO_ROOT="${repo}" PYTHON_DOCKERFILES="app/Dockerfile tool/Dockerfile" \
    GO_DOCKERFILES="Dockerfile" PYTHON_PROJECTS=". app" "${script}" "$@" 2>&1)
  rc=$?
}

# snapshot REPO : the content of every synced file, for change detection.
snapshot() {
  (cd "$1" && cat .python-version app/.python-version pyproject.toml app/pyproject.toml \
    uv.lock app/uv.lock .go-version 2>/dev/null)
}

# --- Happy path: a Dependabot docker update -----------------------------------

repo=$(new_repo bump 3.16-slim 3.16-slim 1.28 3.15 1.27)
run "${repo}"
if [[ "${rc}" == 0 &&
  "$(cat "${repo}/.python-version")" == 3.16 && "$(cat "${repo}/app/.python-version")" == 3.16 &&
  "$(grep '^requires-python' "${repo}/app/pyproject.toml")" == 'requires-python = ">=3.16"' &&
  "$(grep '^requires-python' "${repo}/pyproject.toml")" == 'requires-python = ">=3.16"' &&
  "$(cat "${repo}/.go-version")" == 1.28 ]]; then
  pass "a docker bump is copied to .python-version, requires-python and .go-version"
else
  fail "a docker bump is copied to .python-version, requires-python and .go-version" "rc=${rc}; ${out}"
fi
if grep -q 'requires-python = ">=3.16"' "${repo}/uv.lock" "${repo}/app/uv.lock" &&
  ! grep -q '3.15' "${repo}/uv.lock" "${repo}/app/uv.lock"; then
  pass "each uv.lock is re-locked for the new Python"
else
  fail "each uv.lock is re-locked for the new Python" "$(grep -h requires-python "${repo}/uv.lock" "${repo}/app/uv.lock")"
fi
run "${repo}" --check
if [[ "${rc}" == 0 ]] && grep -q "In sync with the Docker images: python 3.16, golang 1.28" <<<"${out}"; then
  pass "--check passes after a sync"
else
  fail "--check passes after a sync" "rc=${rc}; ${out}"
fi

# --- Sad path ----------------------------------------------------------------

repo=$(new_repo stale 3.16-slim 3.16-slim 1.28 3.15 1.27)
before=$(snapshot "${repo}")
run "${repo}" --check
if [[ "${rc}" == 1 && "$(snapshot "${repo}")" == "${before}" ]] &&
  grep -q "^  \./\.python-version: '3.15' should be '3.16'" <<<"${out}" &&
  grep -q "^  app/pyproject.toml requires-python" <<<"${out}" &&
  grep -q "^  .go-version: '1.27' should be '1.28'" <<<"${out}"; then
  pass "--check lists every stale file, exits 1 and changes nothing"
else
  fail "--check lists every stale file, exits 1 and changes nothing" "rc=${rc}; ${out}"
fi

repo=$(new_repo disagree 3.16-slim 3.15-slim 1.27 3.15 1.27)
before=$(snapshot "${repo}")
run "${repo}"
if [[ "${rc}" != 0 && "$(snapshot "${repo}")" == "${before}" ]] &&
  grep -q "python:3.16 in app/Dockerfile but python:3.15 in tool/Dockerfile" <<<"${out}"; then
  pass "images that disagree are rejected before anything is written"
else
  fail "images that disagree are rejected before anything is written" "rc=${rc}; ${out}"
fi

repo=$(new_repo no-from 3.15-slim 3.15-slim 1.27 3.15 1.27)
echo "FROM scratch" >"${repo}/tool/Dockerfile"
run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q "tool/Dockerfile has no 'FROM python:X.Y' line" <<<"${out}"; then
  pass "a Dockerfile without the image is rejected"
else
  fail "a Dockerfile without the image is rejected" "rc=${rc}; ${out}"
fi

repo=$(new_repo two-versions 3.15-slim 3.15-slim 1.27 3.15 1.27)
printf 'FROM python:3.14-slim AS old\n' >>"${repo}/tool/Dockerfile"
run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q "tool/Dockerfile uses several python versions: 3.14,3.15" <<<"${out}"; then
  pass "a Dockerfile with two versions of the image is rejected"
else
  fail "a Dockerfile with two versions of the image is rejected" "rc=${rc}; ${out}"
fi

repo=$(new_repo missing-file 3.15-slim 3.15-slim 1.27 3.15 1.27)
rm "${repo}/Dockerfile"
run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q "Dockerfile not found" <<<"${out}"; then
  pass "a missing Dockerfile is rejected"
else
  fail "a missing Dockerfile is rejected" "rc=${rc}; ${out}"
fi

repo=$(new_repo no-requires 3.15-slim 3.15-slim 1.27 3.15 1.27)
sed -i.bak '/^requires-python/d' "${repo}/app/pyproject.toml"
run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q "app/pyproject.toml has no requires-python" <<<"${out}"; then
  pass "a project without requires-python is rejected"
else
  fail "a project without requires-python is rejected" "rc=${rc}; ${out}"
fi

run "${repo}" --bogus
if [[ "${rc}" != 0 ]] && grep -q "unknown argument" <<<"${out}"; then
  pass "an unknown argument is rejected"
else
  fail "an unknown argument is rejected" "rc=${rc}; ${out}"
fi

# --- Edge cases --------------------------------------------------------------

repo=$(new_repo idempotent 3.15-slim 3.15-slim 1.27 3.15 1.27)
before=$(snapshot "${repo}")
run "${repo}"
if [[ "${rc}" == 0 && "$(snapshot "${repo}")" == "${before}" ]] && ! grep -q "updated" <<<"${out}"; then
  pass "an in-sync repo is left unchanged"
else
  fail "an in-sync repo is left unchanged" "rc=${rc}; ${out}"
fi

repo=$(new_repo missing-version-files 3.15-slim 3.15-slim 1.27 3.15 1.27)
rm "${repo}/.go-version" "${repo}/app/.python-version"
run "${repo}"
if [[ "${rc}" == 0 && "$(cat "${repo}/.go-version")" == 1.27 && "$(cat "${repo}/app/.python-version")" == 3.15 ]]; then
  pass "missing .go-version and .python-version are created"
else
  fail "missing .go-version and .python-version are created" "rc=${rc}; ${out}"
fi

repo=$(new_repo plain-tags 3.15 3.15-slim-trixie 1.27-trixie 3.15 1.27)
sed -i.bak "s/@${DIGEST}//" "${repo}/tool/Dockerfile"
run "${repo}" --check
if [[ "${rc}" == 0 ]]; then
  pass "tags without suffix or digest, and with an OS suffix, are read"
else
  fail "tags without suffix or digest, and with an OS suffix, are read" "rc=${rc}; ${out}"
fi

# --- Seam: the version scripts read what this script writes ------------------

repo=$(new_repo seam 3.16-slim 3.16-slim 1.28 3.15 1.27)
run "${repo}"
printf 'module example.com/x\n\ngo 1.21.0\n' >"${repo}/go.mod"
printf '{"3.16":{"status":"bugfix","end_of_life":"2032-10"}}' >"${work}/cycle.json"
printf '[{"version":"go1.28.1","stable":true},{"version":"go1.27.4","stable":true}]' >"${work}/dl.json"
py=$(REPO_ROOT="${repo}" PYTHON_PROJECTS=". app" PY_RELEASES_JSON="${work}/cycle.json" \
  "${scripts_dir}/python-versions.sh" 2>&1)
go=$(REPO_ROOT="${repo}" GO_MOD="${repo}/go.mod" GO_DL_JSON="${work}/dl.json" \
  "${scripts_dir}/go-versions.sh" 2>&1)
if [[ "${py}" == $'primary=3.16\nmatrix=["3.16"]' && "$(head -1 <<<"${go}")" == "primary=1.28" ]]; then
  pass "python-versions.sh and go-versions.sh pick up the synced versions"
else
  fail "python-versions.sh and go-versions.sh pick up the synced versions" "python: ${py}; go: ${go}"
fi

# --- Conformance: this repository is in sync ----------------------------------

if out=$("${script}" --check 2>&1); then
  pass "this repository is in sync with its Docker images (${out#In sync with the Docker images: })"
else
  fail "this repository is in sync with its Docker images" "${out}"
fi

# Every external image is `name:tag@sha256:...` with no OS codename in the tag,
# so Dependabot can bump it and a retired distribution release cannot linger.
# Stage references (FROM builder) and scratch are not images; LOCAL_IMAGES are
# built by the workflows and test scripts themselves.
LOCAL_IMAGES="otelcol-dataset dataset-dummy-server logs-generator telemetrygen"
unpinned=$(cd "${repo_root}" && {
  git ls-files -- 'Dockerfile*' '*/Dockerfile*' | grep -vE '^(dataset-go|opentelemetry-collector-|scalyr-opentelemetry-)' |
    while read -r f; do
      stages=$(sed -nE 's/^FROM .* AS ([^ ]+)$/\1/Ip' "${f}")
      sed -nE 's/^FROM( --platform=[^ ]+)? ([^ ]+).*/\2/p' "${f}" | while read -r image; do
        [[ "${image}" == scratch ]] && continue
        grep -qxF "${image}" <<<"${stages}" && continue
        echo "${f}: ${image}"
      done
    done
  git ls-files -- 'scripts/*docker-compose.y*ml' | while read -r f; do
    sed -nE 's/^ *image: *([^ #]+).*/\1/p' "${f}" | while read -r image; do
      grep -qwF "${image%%:*}" <<<"${LOCAL_IMAGES}" && continue
      echo "${f}: ${image}"
    done
  done
} | grep -vE ': [^ ]+:[0-9][^ @]*@sha256:[0-9a-f]{64}$' ; cd "${repo_root}" &&
  git ls-files -- 'Dockerfile*' '*/Dockerfile*' 'scripts/*docker-compose.y*ml' |
  grep -vE '^(dataset-go|opentelemetry-collector-|scalyr-opentelemetry-)' |
  xargs grep -nE '(FROM|image:).*(buster|bullseye|bookworm|trixie|forky)' || true)
if [[ -z "${unpinned}" ]]; then
  pass "every external image is pinned by version tag and digest, without an OS codename"
else
  fail "every external image is pinned by version tag and digest, without an OS codename" "${unpinned}"
fi

echo
echo "${passed} passed, ${failed} failed"
[[ "${failed}" == 0 ]]
