#!/usr/bin/env bash
# Copyright 2026 SentinelOne, Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# Tests for scripts/install-dev-tools.sh. The script itself only ever sees fake
# `uv` and `go` binaries that record their arguments. The seam and conformance
# cases use the real uv against pyproject.toml, uv.lock and
# .pre-commit-config.yaml: they run `uv sync --frozen` (creating .venv, and
# downloading on a cold cache) and are skipped without uv, except on CI.
#
# Usage: scripts/install-dev-tools_test.sh

set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "${scripts_dir}/.." && pwd)"
script="${scripts_dir}/install-dev-tools.sh"
# A space in the path checks that the script quotes what it is given.
work="$(mktemp -d)/with space"
mkdir -p "${work}"
trap 'rm -rf "$(dirname "${work}")"' EXIT

passed=0
failed=0

# skip MESSAGE : a check that could not run; a failure on CI, where it must run.
skip() {
  if [[ -n "${CI:-}" ]]; then
    fail "$1" "skipped on CI"
  else
    echo "skip - $1"
  fi
}

pass() {
  passed=$((passed + 1))
  echo "ok   - $1"
}
fail() {
  failed=$((failed + 1))
  echo "FAIL - $1" >&2
  if [[ -n "${2:-}" ]]; then echo "       $2" >&2; fi
}

# fake_bin DIR NAME [EXIT_STATUS] : a binary that logs "NAME ARGS..." to ${calls}.
fake_bin() {
  mkdir -p "$1"
  cat >"$1/$2" <<EOF
#!/usr/bin/env bash
echo "$2 \$*" >>"\${calls}"
exit ${3:-0}
EOF
  chmod +x "$1/$2"
}

# Minimal PATH with the tools the script itself needs, but none of uv/go.
base_bin="${work}/base-bin"
mkdir -p "${base_bin}"
for tool in bash env dirname cat; do
  ln -s "$(command -v "${tool}")" "${base_bin}/${tool}"
done

# run BIN_DIR [CWD] : runs the script with only BIN_DIR and base tools on PATH.
run() {
  local bin="$1" cwd="${2:-${repo_root}}"
  calls="${work}/calls"
  : >"${calls}"
  out=$(cd "${cwd}" && calls="${calls}" PATH="${bin}:${base_bin}" "${script}" 2>&1)
  rc=$?
}

# --- Happy path --------------------------------------------------------------

ok_bin="${work}/ok-bin"
fake_bin "${ok_bin}" uv
fake_bin "${ok_bin}" go
run "${ok_bin}"

if [[ "${rc}" == 0 ]]; then
  pass "succeeds when uv and go are available"
else
  fail "succeeds when uv and go are available" "rc=${rc}; output: ${out}"
fi

first_two=$(head -2 "${calls}")
want=$'uv sync --frozen\nuv run --frozen pre-commit install'
if [[ "${first_two}" == "${want}" ]]; then
  pass "syncs the locked tools, then installs the git hook with the locked pre-commit"
else
  fail "syncs the locked tools, then installs the git hook with the locked pre-commit" "got: ${first_two}"
fi

if [[ "$(sed -n '3p' "${calls}")" == "go -C ${repo_root}/tools build tool" ]]; then
  pass "builds the Go tools pinned in tools/go.mod after the Python tools"
else
  fail "builds the Go tools pinned in tools/go.mod after the Python tools" "calls: $(cat "${calls}")"
fi

want=$'uv sync --frozen --project '"${repo_root}"$'/dummy-server\nuv sync --frozen --project '"${repo_root}"'/logs-generator'
if [[ "$(sed -n '4,$p' "${calls}")" == "${want}" ]]; then
  pass "syncs each Python project from its own uv.lock, last"
else
  fail "syncs each Python project from its own uv.lock, last" "calls: $(cat "${calls}")"
fi

# --- Sad path ----------------------------------------------------------------

no_uv_bin="${work}/no-uv-bin"
fake_bin "${no_uv_bin}" go
run "${no_uv_bin}"
if [[ "${rc}" != 0 ]] && grep -q 'docs.astral.sh/uv' <<<"${out}" && [[ ! -s "${calls}" ]]; then
  pass "fails with an install hint, before installing anything, when uv is missing"
else
  fail "fails with an install hint, before installing anything, when uv is missing" \
    "rc=${rc}; calls: $(cat "${calls}"); output: ${out}"
fi

bad_uv_bin="${work}/bad-uv-bin"
fake_bin "${bad_uv_bin}" uv 3
fake_bin "${bad_uv_bin}" go
run "${bad_uv_bin}"
if [[ "${rc}" != 0 ]] && [[ "$(cat "${calls}")" == "uv sync --frozen" ]]; then
  pass "stops at the first failing step"
else
  fail "stops at the first failing step" "rc=${rc}; calls: $(cat "${calls}")"
fi

no_go_bin="${work}/no-go-bin"
fake_bin "${no_go_bin}" uv
run "${no_go_bin}"
if [[ "${rc}" != 0 ]] && grep -q 'go.dev/doc/install' <<<"${out}" && [[ ! -s "${calls}" ]]; then
  pass "fails with an install hint, before installing anything, when go is missing"
else
  fail "fails with an install hint, before installing anything, when go is missing" \
    "rc=${rc}; calls: $(cat "${calls}"); output: ${out}"
fi

# --- Edge cases --------------------------------------------------------------

run "${ok_bin}" "${repo_root}/scripts"
if [[ "${rc}" == 0 ]] && [[ "$(head -1 "${calls}")" == "uv sync --frozen" ]]; then
  pass "works when started from a subdirectory"
else
  fail "works when started from a subdirectory" "rc=${rc}; output: ${out}"
fi

# --- Seam and conformance: every uv project (dev tools and the Python apps) ---

# Every directory with a pyproject.toml must be a uv project; Poetry is gone.
uv_projects=". dummy-server logs-generator"
found_projects=$(cd "${repo_root}" && git ls-files -- '*pyproject.toml' | xargs -n1 dirname | sort | tr '\n' ' ')
if [[ "${found_projects}" == "$(tr ' ' '\n' <<<"${uv_projects}" | sort | tr '\n' ' ')" ]]; then
  pass "the checked uv projects are every pyproject.toml in the repo"
else
  fail "the checked uv projects are every pyproject.toml in the repo" "found: ${found_projects}"
fi
leftovers=$(cd "${repo_root}" && {
  git ls-files -- '*poetry.lock'
  git ls-files -z -- '*pyproject.toml' '*/Dockerfile' '*/Makefile' |
    grep -zvE '^(dataset-go|opentelemetry-collector-contrib|opentelemetry-collector-releases|scalyr-opentelemetry-collector-contrib)/' |
    xargs -0 grep -il 'poetry' || true
})
if [[ -z "${leftovers}" ]]; then
  pass "no Poetry left in the uv projects"
else
  fail "no Poetry left in the uv projects" "${leftovers}"
fi

# ruff and ty (root dev tools) replaced black, flake8, isort and mypy.
old_linters=$(cd "${repo_root}" &&
  grep -nE '"(black|flake8|isort|mypy)[<>=~! ]' -- */pyproject.toml pyproject.toml || true)
if [[ -z "${old_linters}" ]]; then
  pass "no black/flake8/isort/mypy left; ruff and ty replace them"
else
  fail "no black/flake8/isort/mypy left; ruff and ty replace them" "${old_linters}"
fi

# Each Python app gets its own ty hook, run against its own .venv: the root
# .venv lacks the app's dependencies, so ty would report unresolved imports.
for project in ${uv_projects}; do
  [[ "${project}" == . ]] && continue
  if grep -qE "^ *entry: uv run --frozen ty check --project ${project} --python ${project}/\\.venv$" \
    "${repo_root}/.pre-commit-config.yaml"; then
    pass "ty checks ${project} against ${project}/.venv"
  else
    fail "ty checks ${project} against ${project}/.venv"
  fi
done

# ruff lints the apps at their Python version, not the dev tools' 3.15.
ruff_target=$(sed -n 's/^target-version = "py3\([0-9]*\)"$/3.\1/p' "${repo_root}/pyproject.toml")
for project in ${uv_projects}; do
  [[ "${project}" == . ]] && continue
  if [[ "${ruff_target}" == "$(cat "${repo_root}/${project}/.python-version")" ]]; then
    pass "ruff target-version (${ruff_target}) matches ${project}/.python-version"
  else
    fail "ruff target-version matches ${project}/.python-version" \
      "target ${ruff_target:-?}, ${project}: $(cat "${repo_root}/${project}/.python-version")"
  fi
done

for project in ${uv_projects}; do
  dir="${repo_root}/${project}"
  label="${project}/uv.lock"
  [[ "${project}" == . ]] && label="uv.lock"

  if command -v uv >/dev/null; then
    if lock_out=$(cd "${dir}" && uv lock --check 2>&1); then
      pass "${label} is up to date with its pyproject.toml"
    else
      fail "${label} is up to date with its pyproject.toml" "${lock_out}"
    fi
  else
    skip "uv not installed; ${label} consistency not checked"
  fi

  # A developer's own index (UV_INDEX_URL, uv.toml) must not leak into the lock.
  other_sources=$(grep -oE 'registry = "[^"]*"|url = "https://[^/"]*' "${dir}/uv.lock" |
    grep -vE 'registry = "https://pypi.org/simple"|url = "https://files.pythonhosted.org' | sort -u)
  if [[ -z "${other_sources}" ]]; then
    pass "${label} resolves only from PyPI"
  else
    fail "${label} resolves only from PyPI" "${other_sources}"
  fi

  # .python-version (what uv installs) must be the requires-python floor, so
  # the version everyone runs is the oldest one the lock promises to support.
  floor=$(sed -n 's/^requires-python = ">=\([0-9.]*\)"$/\1/p' "${dir}/pyproject.toml")
  pinned=$(cat "${dir}/.python-version" 2>/dev/null)
  if [[ -n "${floor}" && "${pinned}" == "${floor}" ]]; then
    pass "${project}/.python-version matches the requires-python floor (${floor})"
  else
    fail "${project}/.python-version matches the requires-python floor" \
      "requires-python >=${floor:-?}, .python-version ${pinned:-missing}"
  fi

  # The image must run the Python the lock was resolved and tested for, and
  # install from the lock (UV_PYTHON_DOWNLOADS=never keeps uv on that Python).
  # (The root Dockerfile builds the Go collector.)
  if [[ "${project}" != . ]]; then
    base=$(sed -n 's/^FROM python:\([0-9.]*\)-.*/\1/p' "${dir}/Dockerfile")
    if [[ "${base}" == "${pinned}" ]]; then
      pass "${project}/Dockerfile uses Python ${pinned}"
    else
      fail "${project}/Dockerfile uses Python ${pinned:-?}" "FROM python:${base:-?}"
    fi
    if grep -q 'uv sync --frozen --no-dev' "${dir}/Dockerfile" &&
      grep -q 'UV_PYTHON_DOWNLOADS=never' "${dir}/Dockerfile"; then
      pass "${project}/Dockerfile installs from uv.lock into the image's Python"
    else
      fail "${project}/Dockerfile installs from uv.lock into the image's Python"
    fi
  fi
done

# --- Conformance: every local hook runs a tool pinned in pyproject.toml -------

# Tools named by `entry: uv run --frozen <tool>` in .pre-commit-config.yaml.
hook_tools=$(sed -n 's/^ *entry: *uv run --frozen \([^ ]*\).*/\1/p' \
  "${repo_root}/.pre-commit-config.yaml" | sort -u)

if [[ "$(wc -w <<<"${hook_tools}")" -lt 4 ]]; then
  fail "local hooks run through uv" "found only: ${hook_tools:-none}"
else
  pass "local hooks run through uv"
fi
# A tool not provided by the locked environment would make `uv run` fall back
# to whatever is on PATH, unpinned.
if command -v uv >/dev/null && (cd "${repo_root}" && uv sync --frozen --quiet); then
  for tool in ${hook_tools}; do
    if [[ -x "${repo_root}/.venv/bin/${tool}" ]]; then
      pass "hook tool ${tool} comes from uv.lock"
    else
      fail "hook tool ${tool} comes from uv.lock" "not in .venv/bin; add its package to pyproject.toml"
    fi
  done
else
  skip "uv not installed or sync failed; hook tools not checked against uv.lock"
fi

# Tools named by `entry: scripts/go-tool.sh <tool>`.
go_hook_tools=$(sed -n 's|^ *entry: *scripts/go-tool.sh \([^ ]*\).*|\1|p' \
  "${repo_root}/.pre-commit-config.yaml" | sort -u)
if [[ "$(wc -w <<<"${go_hook_tools}")" -lt 2 ]]; then
  fail "Go hooks run through go tool" "found only: ${go_hook_tools:-none}"
else
  pass "Go hooks run through go tool"
fi
# The `tool` block of tools/go.mod, one import path per line.
go_tools=$(sed -n '/^tool (/,/^)/p' "${repo_root}/tools/go.mod")
for tool in ${go_hook_tools}; do
  if grep -qE "/${tool}\$" <<<"${go_tools}"; then
    pass "Go hook tool ${tool} is pinned in tools/go.mod"
  else
    fail "Go hook tool ${tool} is pinned in tools/go.mod"
  fi
done

# Per hook block: the entry must run a pinned tool, unless the hook is
# `language: fail` (it runs nothing; its entry is the error message).
unpinned=$( {
  grep -nE '^ *repo:' "${repo_root}/.pre-commit-config.yaml" | grep -vE 'repo: *local$'
  awk '
    function check() {
      if (id != "" && lang != "fail" && entry !~ /^(uv run --frozen |scripts\/go-tool\.sh )/)
        print "hook " id ": entry: " entry
    }
    /^ *- id:/ { check(); id = $3; entry = ""; lang = "" }
    /^ *entry:/ { sub(/^ *entry: */, ""); entry = $0 }
    /^ *language:/ { lang = $2 }
    END { check() }
  ' "${repo_root}/.pre-commit-config.yaml"
} )
if [[ -z "${unpinned}" ]]; then
  pass "every hook is local and runs a pinned tool"
else
  fail "every hook is local and runs a pinned tool" "${unpinned}"
fi

# --- Conformance: the Makefile's OCB builder matches the collector it builds --

# `make exporter-normal-build` runs the builder from tools/go.mod; a builder
# from another release may not build otelcol_version.
builder_pinned=$(sed -n 's|^[[:space:]]*go.opentelemetry.io/collector/cmd/builder v\([^ ]*\).*|\1|p' \
  "${repo_root}/tools/go.mod")
otelcol_version=$(sed -n 's/^ *otelcol_version: *\([^ ]*\).*/\1/p' "${repo_root}/otelcol-builder.yaml")
if [[ -n "${builder_pinned}" && "${builder_pinned}" == "${otelcol_version}" ]]; then
  pass "tools/go.mod pins builder at otelcol_version (${otelcol_version})"
else
  fail "tools/go.mod pins builder at otelcol_version" \
    "builder ${builder_pinned:-missing}, otelcol_version ${otelcol_version:-missing}"
fi
if grep -qE '^[[:space:]]*go.opentelemetry.io/collector/cmd/builder$' <<<"${go_tools}"; then
  pass "builder is a tool in tools/go.mod"
else
  fail "builder is a tool in tools/go.mod"
fi
if grep -qE '^[[:space:]]+\./scripts/go-tool\.sh builder ' "${repo_root}/Makefile"; then
  pass "Makefile runs the pinned builder through scripts/go-tool.sh"
else
  fail "Makefile runs the pinned builder through scripts/go-tool.sh"
fi

echo
echo "${passed} passed, ${failed} failed"
[[ "${failed}" == 0 ]]
