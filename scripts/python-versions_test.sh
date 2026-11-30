#!/usr/bin/env bash
#
# Tests for scripts/python-versions.sh. Runs offline against fixture repos
# (REPO_ROOT, PYTHON_PROJECTS) and fixture release cycles (PY_RELEASES_JSON),
# except the last conformance case, which runs the script on this repository
# against the live release cycle (skipped offline, except on CI).
#
# Usage: scripts/python-versions_test.sh

set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
script="${scripts_dir}/python-versions.sh"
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

# new_repo NAME PROJECT=REQUIRES_PYTHON_LINE... : a fixture repo, prints its path.
# PROJECT "." is the repo root.
new_repo() {
  local dir="${work}/$1" spec project line
  shift
  mkdir -p "${dir}"
  for spec in "$@"; do
    project=${spec%%=*}
    line=${spec#*=}
    mkdir -p "${dir}/${project}"
    printf '[project]\nname = "fixture"\n%s\n' "${line}" >"${dir}/${project}/pyproject.toml"
  done
  echo "${dir}"
}

# cycle FILE VERSION:STATUS... : writes a release-cycle.json style file.
cycle() {
  local file="$1"
  shift
  printf '%s\n' "$@" |
    jq -R 'split(":") | {key: .[0], value: {status: .[1], end_of_life: "2000-01"}}' |
    jq -s from_entries >"${file}"
}

# run REPO PROJECTS RELEASES_JSON [ARGS...] : stdout ${out}, stderr ${err}, status ${rc}.
run() {
  local repo="$1" projects="$2" releases="$3"
  shift 3
  out=$(REPO_ROOT="${repo}" PYTHON_PROJECTS="${projects}" PY_RELEASES_JSON="${releases}" \
    "${script}" "$@" 2>"${work}/stderr")
  rc=$?
  err=$(cat "${work}/stderr")
}

# expect NAME MATRIX_JSON PRIMARY : the last run (default format) succeeded with these values.
expect() {
  local want="primary=$3"$'\n'"matrix=$2"
  if [[ "${rc}" == 0 && "${out}" == "${want}" ]]; then
    pass "$1"
  else
    fail "$1" "rc=${rc}; got '${out}', want '${want}'; stderr: ${err}"
  fi
}

# expect_fail NAME PATTERN : the last run failed, printed nothing on stdout, and stderr matches PATTERN.
expect_fail() {
  if [[ "${rc}" != 0 && -z "${out}" ]] && grep -qE "$2" <<<"${err}"; then
    pass "$1"
  else
    fail "$1" "rc=${rc}, stdout='${out}', wanted failure matching /$2/; stderr: ${err}"
  fi
}

current="${work}/cycle-current.json"
cycle "${current}" 3.16:feature 3.15:bugfix 3.14:bugfix 3.13:security 3.12:security 3.11:security 3.10:end-of-life

# --- Happy path --------------------------------------------------------------

repo=$(new_repo happy '.=requires-python = ">=3.13"' 'app=requires-python = ">=3.13"')
run "${repo}" ". app" "${current}"
expect "floor 3.13 gives every supported minor from 3.13 up" '["3.13","3.14","3.15"]' "3.15"

run "${repo}" ". app" "${current}" --json
if [[ "${rc}" == 0 && "$(jq -c . <<<"${out}")" == '{"matrix":["3.13","3.14","3.15"],"primary":"3.15"}' ]]; then
  pass "--json prints the same values as JSON"
else
  fail "--json prints the same values as JSON" "rc=${rc} out=${out}"
fi

# --- Sad path ----------------------------------------------------------------

repo=$(new_repo eol '.=requires-python = ">=3.10"')
run "${repo}" "." "${current}"
expect_fail "an end-of-life floor fails, naming the date and the supported versions" \
  "Python 3\.10 .*end of life on 2000-01.*3\.11,3\.12,3\.13,3\.14,3\.15"

repo=$(new_repo differ '.=requires-python = ">=3.15"' 'app=requires-python = ">=3.14"')
run "${repo}" ". app" "${current}"
expect_fail "projects with different floors are rejected" "requires-python differs.*>=3\.15.*>=3\.14"

repo=$(new_repo no-floor '.=requires-python = "~=3.15"')
run "${repo}" "." "${current}"
expect_fail "requires-python without a >= floor is rejected" "could not parse requires-python"

repo=$(new_repo missing '.=requires-python = ">=3.15"')
run "${repo}" ". nope" "${current}"
expect_fail "a missing project pyproject.toml is rejected" "nope/pyproject.toml not found"

run "${repo}" "" "${current}"
expect_fail "an empty project list is rejected" "PYTHON_PROJECTS is empty"

echo "this is not json" >"${work}/bad.json"
run "${repo}" "." "${work}/bad.json"
expect_fail "a malformed release cycle is rejected" "cannot parse|no supported releases"

echo "{}" >"${work}/empty.json"
run "${repo}" "." "${work}/empty.json"
expect_fail "an empty release cycle is rejected" "no supported releases"

cycle "${work}/none-supported.json" 3.16:feature 3.15:prerelease 3.10:end-of-life
run "${repo}" "." "${work}/none-supported.json"
expect_fail "a release cycle with no bugfix/security minor is rejected" "no supported releases"

run "${repo}" "." "${work}/does-not-exist.json"
expect_fail "an unreadable release cycle file is rejected" "cannot read"

out=$(REPO_ROOT="${repo}" PYTHON_PROJECTS="." PY_RELEASES_URL="http://127.0.0.1:9/nothing" \
  "${script}" 2>"${work}/stderr")
rc=$?
err=$(cat "${work}/stderr")
expect_fail "an unreachable release cycle URL is rejected" "cannot fetch"

run "${repo}" "." "${current}" --bogus
expect_fail "an unknown argument is rejected" "unknown argument"

# --- Edge cases --------------------------------------------------------------

repo=$(new_repo latest '.=requires-python = ">=3.15"')
run "${repo}" "." "${current}"
expect "floor equal to the newest supported minor gives a single entry" '["3.15"]' "3.15"

repo=$(new_repo ahead '.=requires-python = ">=3.16"')
run "${repo}" "." "${current}"
expect "floor on a not-yet-released minor gives [floor]" '["3.16"]' "3.16"

repo=$(new_repo patch '.=requires-python = ">=3.14.2"')
run "${repo}" "." "${current}"
expect "a patch number in the floor is ignored" '["3.14","3.15"]' "3.15"

repo=$(new_repo spaces '.=requires-python = ">= 3.14"')
run "${repo}" "." "${current}"
expect "a space after >= is accepted" '["3.14","3.15"]' "3.15"

cycle "${work}/double-digit.json" 3.100:bugfix 3.99:security
repo=$(new_repo double-digit '.=requires-python = ">=3.99"')
run "${repo}" "." "${work}/double-digit.json"
expect "minors are compared numerically, not lexically" '["3.99","3.100"]' "3.100"

cycle "${work}/odd-keys.json" 3.15:bugfix 2.7:end-of-life "next:bugfix"
repo=$(new_repo odd-keys '.=requires-python = ">=3.15"')
run "${repo}" "." "${work}/odd-keys.json"
expect "keys that are not <major>.<minor> are ignored" '["3.15"]' "3.15"

# --- Seam: what the workflows consume ----------------------------------------
# The `versions` job appends stdout to $GITHUB_OUTPUT and feeds `matrix` to fromJSON().

repo=$(new_repo seam '.=requires-python = ">=3.14"')
run "${repo}" "." "${current}"
gh_output="${work}/github_output"
printf '%s\n' "${out}" >"${gh_output}"
lines=$(wc -l <"${gh_output}" | tr -d ' ')
keys=$(cut -d= -f1 "${gh_output}" | paste -sd, -)
matrix=$(sed -n 's/^matrix=//p' "${gh_output}")
if [[ "${lines}" == 2 && "${keys}" == "primary,matrix" ]] &&
  jq -e 'type == "array" and all(type == "string")' <<<"${matrix}" >/dev/null; then
  pass "output is two key=value lines and matrix is a JSON string array"
else
  fail "output is two key=value lines and matrix is a JSON string array" "$(cat "${gh_output}")"
fi

# --- Conformance -------------------------------------------------------------

if jq -e --arg floor "3.14" '
     def num: split(".") | map(tonumber);
     all(test("^[0-9]+\\.[0-9]+$"))
       and (. == (unique_by(num) | sort_by(num)))
       and all(num >= ($floor | num))' <<<"${matrix}" >/dev/null; then
  pass "matrix entries are <major>.<minor>, sorted, unique and >= floor"
else
  fail "matrix entries are <major>.<minor>, sorted, unique and >= floor" "${matrix}"
fi

if [[ "$(sed -n 's/^primary=//p' "${gh_output}")" == "$(jq -r '.[-1]' <<<"${matrix}")" ]]; then
  pass "primary is the highest matrix entry"
else
  fail "primary is the highest matrix entry" "$(cat "${gh_output}")"
fi

# This repository, against the live release cycle: the projects agree and the
# floor is still supported.
if live=$("${script}" 2>&1); then
  pass "this repository's Python floor is supported ($(tr '\n' ' ' <<<"${live}"))"
elif grep -q "cannot fetch" <<<"${live}" && [[ -z "${CI:-}" ]]; then
  echo "skip - release cycle unreachable; this repository not checked"
else
  fail "this repository's Python floor is supported" "${live}"
fi

echo
echo "${passed} passed, ${failed} failed"
[[ "${failed}" == 0 ]]
