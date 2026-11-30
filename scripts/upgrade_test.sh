#!/usr/bin/env bash
#
# Tests for scripts/upgrade.sh (and the update-*.sh scripts it runs), offline:
# against a fixture repository, with fake `gh` and `go` on PATH and a `git`
# wrapper that records `git subtree pull` instead of fetching.
#
# Usage: scripts/upgrade_test.sh

set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "${scripts_dir}/.." && pwd)"
script="${scripts_dir}/upgrade.sh"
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

# Fakes. `gh` answers from FAKE_* variables and logs every call; `go` logs;
# `git subtree` logs, every other git command runs for real.
bin="${work}/bin"
mkdir -p "${bin}"
real_git=$(command -v git)
cat >"${bin}/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >>"${CALLS}"
case "$*" in
  *"releases/latest"*) [[ "${FAKE_GH_FAIL:-}" == release ]] && exit 1
    [[ "$*" == *opentelemetry-collector-contrib* ]] && echo "${FAKE_OTEL:-v0.166.0}" || echo "${FAKE_DATASET_GO:-v0.21.0}" ;;
  *compare*) echo "${FAKE_AHEAD:-0}" ;;
  *"git/ref/heads/main"*) echo "abc123" ;;
  *) ;;
esac
EOF
cat >"${bin}/go" <<'EOF'
#!/usr/bin/env bash
echo "go $*" >>"${CALLS}"
EOF
cat >"${bin}/git" <<EOF
#!/usr/bin/env bash
if [[ "\$1" == -c && "\$3" == subtree ]]; then shift 2; fi
if [[ "\$1" == subtree ]]; then
  echo "git \$*" >>"\${CALLS}"
  if [[ "\$2" == pull && " \${FAKE_SPLIT_MISSING:-} " == *" \$4 "* ]]; then
    echo "fatal: could not rev-parse split hash 5f4d19 from commit 9ddbd0" >&2; exit 1
  fi
  if [[ "\$2" == pull && " \${FAKE_CONFLICT:-} " == *" \$4 "* ]]; then
    echo "CONFLICT (content): Merge conflict in \$4/a.txt" >&2; exit 1
  fi
  exit 0
fi
exec "${real_git}" "\$@"
EOF
chmod +x "${bin}/gh" "${bin}/go" "${bin}/git"

# new_repo NAME : a fixture repository at OTel 0.106.1 / dataset-go v0.20.0.
new_repo() {
  local dir="${work}/$1"
  mkdir -p "${dir}/scalyr-opentelemetry-collector-contrib/cmd/otelcontribcol" "${dir}/tools"
  cat >"${dir}/otelcol-builder.yaml" <<'EOF'
dist:
  name: otelcol-dataset
  version: 0.106.1-datasetexporter-dev
  otelcol_version: 0.106.1
exporters:
  - gomod: go.opentelemetry.io/collector/exporter/otlpexporter v0.106.1
  - gomod: example.com/not-a-version v0x106y1
replaces:
  - github.com/scalyr/dataset-go v0.20.0 => ./../dataset-go
EOF
  cat >"${dir}/scalyr-opentelemetry-collector-contrib/cmd/otelcontribcol/builder-config.yaml" <<'EOF'
dist:
  module: github.com/open-telemetry/opentelemetry-collector-contrib/cmd/otelcontribcol
  name: otelcontribcol
  description: Local OpenTelemetry Collector Contrib binary, testing only.
  output_path: ./cmd/otelcontribcol
  version: 0.106.1-dev
  otelcol_version: 0.106.1
exporters:
  - gomod: github.com/open-telemetry/opentelemetry-collector-contrib/exporter/datasetexporter v0.106.1
replaces:
  - github.com/open-telemetry/opentelemetry-collector-contrib/exporter/datasetexporter => ../../exporter/datasetexporter
  - github.com/mattn/go-ieproxy => github.com/mattn/go-ieproxy v0.0.1
EOF
  printf 'FROM golang:1.26 AS builder\nRUN go install go.opentelemetry.io/collector/cmd/builder@v0.106.1\n' >"${dir}/Dockerfile"
  cp "${dir}/Dockerfile" "${dir}/Dockerfile.contrib_datasetexporter_latest"
  touch "${dir}/otelcol-builder.datasetexporter-latest.yaml"
  mkdir -p "${dir}/dataset-go" && echo old >"${dir}/dataset-go/a.txt"
  (cd "${dir}" && "${real_git}" init -q && "${real_git}" add -A &&
    "${real_git}" -c user.name=t -c user.email=t@t commit -qm init)
  echo "${dir}"
}

# run REPO [ARGS...] : output in ${out}, status in ${rc}, fake calls in ${CALLS}.
run() {
  local repo="$1"
  shift
  CALLS="${work}/calls"
  : >"${CALLS}"
  # The script commits (subtree re-add); CI runners have no git identity.
  out=$(cd "${repo}" && CALLS="${CALLS}" PATH="${bin}:${PATH}" REPO_ROOT="${repo}" \
    GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
    UPGRADE_SUMMARY="${work}/summary.md" "${script}" "$@" 2>&1)
  rc=$?
}

# --- Happy path --------------------------------------------------------------

repo=$(new_repo happy)
: >"${work}/summary.md"
run "${repo}"
if [[ "${rc}" == 0 ]] &&
  grep -q '^  otelcol_version: 0.166.0$' "${repo}/otelcol-builder.yaml" &&
  grep -q 'otlpexporter v0.166.0$' "${repo}/otelcol-builder.yaml" &&
  grep -q 'github.com/scalyr/dataset-go v0.21.0 =>' "${repo}/otelcol-builder.yaml" &&
  grep -q 'builder@v0.166.0$' "${repo}/Dockerfile" "${repo}/Dockerfile.contrib_datasetexporter_latest"; then
  pass "bumps OTel and dataset-go to the latest releases in the builder config and Dockerfiles"
else
  fail "bumps OTel and dataset-go to the latest releases in the builder config and Dockerfiles" "rc=${rc}; ${out}"
fi
if grep -q '^go -C .*/tools get go.opentelemetry.io/collector/cmd/builder@v0.166.0$' "${CALLS}"; then
  pass "bumps the pinned OCB builder in tools/go.mod"
else
  fail "bumps the pinned OCB builder in tools/go.mod" "$(cat "${CALLS}")"
fi
generated="${repo}/otelcol-builder.datasetexporter-latest.yaml"
if grep -q '^  name: otelcol-contrib-datasetexporter-latest$' "${generated}" &&
  [[ "$(grep -c '^  output_path:' "${generated}")" == 1 ]] && grep -q '^  output_path: ./_build$' "${generated}" &&
  ! grep -q 'module:' "${generated}" && ! grep -q '=> \.\./\.\./' "${generated}" &&
  grep -q 'datasetexporter => ./../scalyr-opentelemetry-collector-contrib/exporter/datasetexporter$' "${generated}" &&
  grep -q 'go-ieproxy => github.com/mattn/go-ieproxy v0.0.1$' "${generated}"; then
  pass "regenerates the datasetexporter-latest builder config"
else
  fail "regenerates the datasetexporter-latest builder config" "$(cat "${generated}")"
fi
if grep -q '| OpenTelemetry Collector (contrib) | v0.106.1 | v0.166.0 |' "${work}/summary.md" &&
  grep -q '| dataset-go | v0.20.0 | v0.21.0 |' "${work}/summary.md"; then
  pass "writes the summary table for the PR"
else
  fail "writes the summary table for the PR" "$(cat "${work}/summary.md")"
fi

# --- Subtrees: where scalyr-opentelemetry-collector-contrib comes from --------

if grep -q '^git subtree pull --prefix scalyr-opentelemetry-collector-contrib https://github.com/open-telemetry/opentelemetry-collector-contrib.git main --squash' "${CALLS}" &&
  [[ "$(grep -c '^git subtree pull' "${CALLS}")" == 4 ]]; then
  pass "pulls all four subtrees; a fork without own commits is replaced by upstream main"
else
  fail "pulls all four subtrees; a fork without own commits is replaced by upstream main" "$(cat "${CALLS}")"
fi

repo=$(new_repo fork-ahead)
FAKE_AHEAD=3 run "${repo}"
if [[ "${rc}" == 0 ]] && grep -q 'has 3 commits of its own and was not synced' <<<"${out}" &&
  grep -q 'scalyr-opentelemetry-collector-contrib https://github.com/scalyr/opentelemetry-collector-contrib.git datasetexporter-latest' "${CALLS}"; then
  pass "a fork with own commits is pulled as is, with a staleness warning"
else
  fail "a fork with own commits is pulled as is, with a staleness warning" "rc=${rc}; ${out}"
fi

repo=$(new_repo sync-fork)
run "${repo}" --sync-fork
if [[ "${rc}" == 0 ]] && grep -q 'gh api -X POST repos/scalyr/opentelemetry-collector-contrib/merge-upstream -f branch=main' "${CALLS}" &&
  grep -q 'gh api -X PATCH repos/scalyr/opentelemetry-collector-contrib/git/refs/heads/datasetexporter-latest -f sha=abc123' "${CALLS}" &&
  grep -q 'contrib.git datasetexporter-latest --squash' "${CALLS}"; then
  pass "--sync-fork syncs the fork, fast-forwards its branch and pulls from it"
else
  fail "--sync-fork syncs the fork, fast-forwards its branch and pulls from it" "rc=${rc}; $(cat "${CALLS}")"
fi

repo=$(new_repo split-missing)
FAKE_SPLIT_MISSING=dataset-go run "${repo}"
if [[ "${rc}" == 0 ]] && grep -q 'no longer has the commit dataset-go was last pulled at' <<<"${out}" &&
  grep -q '^git subtree add --prefix dataset-go https://github.com/scalyr/dataset-go.git main --squash' "${CALLS}" &&
  [[ ! -e "${repo}/dataset-go/a.txt" ]] &&
  [[ "$(cd "${repo}" && git log -1 --format=%s HEAD)" == "Remove subtree dataset-go to re-add it from https://github.com/scalyr/dataset-go.git main" ]] &&
  [[ "$(grep -c '^git subtree pull' "${CALLS}")" == 4 ]]; then
  pass "a subtree whose upstream rewrote its history is re-added, and the others still pulled"
else
  fail "a subtree whose upstream rewrote its history is re-added, and the others still pulled" "rc=${rc}; ${out}; $(cat "${CALLS}")"
fi

# --- Sad path ----------------------------------------------------------------

repo=$(new_repo conflict)
FAKE_CONFLICT=opentelemetry-collector-contrib run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q 'git subtree pull of opentelemetry-collector-contrib failed; resolve it by hand' <<<"${out}" &&
  ! grep -q 'subtree add' "${CALLS}" && [[ -e "${repo}/dataset-go/a.txt" ]]; then
  pass "a subtree merge conflict stops the upgrade without re-adding anything"
else
  fail "a subtree merge conflict stops the upgrade without re-adding anything" "rc=${rc}; ${out}"
fi

repo=$(new_repo sync-fork-ahead)
FAKE_AHEAD=2 run "${repo}" --sync-fork
if [[ "${rc}" != 0 ]] && grep -q 'has 2 commits of its own; merge main into it by hand' <<<"${out}" &&
  ! grep -q 'git/refs/heads/datasetexporter-latest' "${CALLS}" && ! grep -q '^git subtree' "${CALLS}"; then
  pass "--sync-fork refuses to move a fork branch with own commits"
else
  fail "--sync-fork refuses to move a fork branch with own commits" "rc=${rc}; ${out}"
fi

repo=$(new_repo dirty)
echo change >>"${repo}/Dockerfile"
run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q 'working tree is not clean' <<<"${out}" && ! grep -q '^git subtree' "${CALLS}"; then
  pass "a dirty working tree is rejected before pulling subtrees"
else
  fail "a dirty working tree is rejected before pulling subtrees" "rc=${rc}; ${out}"
fi

repo=$(new_repo bad-args)
run "${repo}" --otel-version 0.166
if [[ "${rc}" != 0 ]] && grep -q "versions must look like v1.2.3, got '0.166'" <<<"${out}"; then
  pass "a malformed target version is rejected"
else
  fail "a malformed target version is rejected" "rc=${rc}; ${out}"
fi
run "${repo}" --bogus
if [[ "${rc}" != 0 ]] && grep -q "unknown argument '--bogus'" <<<"${out}"; then
  pass "an unknown argument is rejected"
else
  fail "an unknown argument is rejected" "rc=${rc}; ${out}"
fi
FAKE_GH_FAIL=release run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q 'cannot read the latest release' <<<"${out}" && [[ -z "$(cd "${repo}" && git status --porcelain)" ]]; then
  pass "a failed release lookup stops before changing anything"
else
  fail "a failed release lookup stops before changing anything" "rc=${rc}; ${out}"
fi
FAKE_OTEL=latest run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q "unexpected latest release tag" <<<"${out}"; then
  pass "a release tag that is not vX.Y.Z is rejected"
else
  fail "a release tag that is not vX.Y.Z is rejected" "rc=${rc}; ${out}"
fi

repo=$(new_repo no-version)
sed -i.bak '/otelcol_version/d' "${repo}/otelcol-builder.yaml" && rm "${repo}/otelcol-builder.yaml.bak"
(cd "${repo}" && git -c user.name=t -c user.email=t@t commit -qam drop)
run "${repo}"
if [[ "${rc}" != 0 ]] && grep -q 'no otelcol_version in' <<<"${out}"; then
  pass "a builder config without otelcol_version is rejected"
else
  fail "a builder config without otelcol_version is rejected" "rc=${rc}; ${out}"
fi

# --- Edge cases --------------------------------------------------------------

repo=$(new_repo up-to-date)
run "${repo}" --skip-subtrees --otel-version v0.106.1 --dataset-go-version v0.20.0
first=$(cd "${repo}" && git diff)
run "${repo}" --skip-subtrees --otel-version v0.106.1 --dataset-go-version v0.20.0
if [[ "${rc}" == 0 && "$(cd "${repo}" && git diff)" == "${first}" ]] &&
  ! grep -qE '^go |subtree' "${CALLS}" && ! grep -q 'Updated .*otelcol-builder.yaml' <<<"${out}"; then
  pass "already at the target: only the generated config is (re)written, and a rerun changes nothing"
else
  fail "already at the target: only the generated config is (re)written, and a rerun changes nothing" "rc=${rc}; ${out}"
fi

repo=$(new_repo explicit)
run "${repo}" --skip-subtrees --otel-version v0.150.2
if [[ "${rc}" == 0 ]] && grep -q '^  otelcol_version: 0.150.2$' "${repo}/otelcol-builder.yaml" &&
  ! grep -q 'opentelemetry-collector-contrib/releases/latest' "${CALLS}"; then
  pass "an explicit --otel-version is used without asking GitHub"
else
  fail "an explicit --otel-version is used without asking GitHub" "rc=${rc}; ${out}"
fi
if grep -q 'v0x106y1' "${repo}/otelcol-builder.yaml"; then
  pass "versions are replaced literally (the dots are not wildcards)"
else
  fail "versions are replaced literally (the dots are not wildcards)" "$(cat "${repo}/otelcol-builder.yaml")"
fi

# --- Conformance -------------------------------------------------------------

# The subtrees upgrade.sh pulls are the ones `make subtrees-pull` and the
# pre-commit exclude list know about.
script_prefixes=$(sed -n '/^ *done <<EOF$/,/^EOF$/p' "${script}" | awk '$1 != "done" && $1 != "EOF" {print $1}' | sort)
make_prefixes=$(sed -nE 's/.*git subtree pull --prefix ([^ ]+) .*/\1/p' "${repo_root}/Makefile" | sort)
precommit_prefixes=$(sed -n '/^exclude: >/,/^ *)\$$/p' "${repo_root}/.pre-commit-config.yaml" |
  sed -nE 's#^ +([a-z-]+)/\.\*\|?$#\1#p' | sort)
if [[ -n "${script_prefixes}" && "${script_prefixes}" == "${make_prefixes}" && "${script_prefixes}" == "${precommit_prefixes}" ]]; then
  pass "upgrade.sh, make subtrees-pull and the pre-commit excludes list the same subtrees"
else
  fail "upgrade.sh, make subtrees-pull and the pre-commit excludes list the same subtrees" \
    "upgrade.sh: $(echo ${script_prefixes}); Makefile: $(echo ${make_prefixes}); pre-commit: $(echo ${precommit_prefixes})"
fi

# Regenerating this repository's builder config from its subtree is a no-op.
before=$(cat "${repo_root}/otelcol-builder.datasetexporter-latest.yaml")
"${scripts_dir}/update-builder-config.sh" >/dev/null
if [[ "$(cat "${repo_root}/otelcol-builder.datasetexporter-latest.yaml")" == "${before}" ]]; then
  pass "otelcol-builder.datasetexporter-latest.yaml is what update-builder-config.sh generates"
else
  printf '%s\n' "${before}" >"${repo_root}/otelcol-builder.datasetexporter-latest.yaml"
  fail "otelcol-builder.datasetexporter-latest.yaml is what update-builder-config.sh generates" \
    "regenerate it with scripts/update-builder-config.sh"
fi

# Nothing in .github/workflows/ pins the OTel version: a GITHUB_TOKEN push (the
# upgrade workflow) may not change those files.
otel=$(sed -nE 's/^ *otelcol_version: *([0-9.]+) *$/\1/p' "${repo_root}/otelcol-builder.yaml")
if ! grep -rqF "${otel}" "${repo_root}/.github/workflows/"; then
  pass "no workflow file pins the OTel version (${otel})"
else
  fail "no workflow file pins the OTel version (${otel})" "$(grep -rnF "${otel}" "${repo_root}/.github/workflows/")"
fi

echo
echo "${passed} passed, ${failed} failed"
[[ "${failed}" == 0 ]]
