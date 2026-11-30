#!/usr/bin/env bash
#
# Upgrades the collector build to the latest OpenTelemetry Collector Contrib
# and dataset-go releases: the README's "How To Upgrade" steps as one script.
# .github/workflows/upgrade.yaml runs it weekly on a fresh branch and opens a
# PR, whose CI then builds the images and runs the e2e tests.
#
#   1. The scalyr/opentelemetry-collector-contrib fork. Its datasetexporter-latest
#      branch is what the scalyr-opentelemetry-collector-contrib subtree tracks.
#      With --sync-fork (needs a token with write access to the fork), the fork's
#      main is synced with upstream and datasetexporter-latest fast-forwarded to
#      it. Without it, when datasetexporter-latest carries no commits of its own,
#      its content would equal upstream main after that sync, so the subtree is
#      pulled from upstream main directly; with commits of its own it is pulled
#      from the fork as is, and a warning says it may be stale.
#   2. Pull every subtree (git subtree pull --squash).
#   3. Regenerate otelcol-builder.datasetexporter-latest.yaml.
#   4. Bump the OTel version (scripts/update-otel-version.sh).
#   5. Bump the dataset-go version (scripts/update-dataset-go-version.sh).
#
# It only changes the working tree and commits subtree merges (git subtree
# requires that); it never pushes. Run it on a clean branch.
#
# Usage:
#   scripts/upgrade.sh [--sync-fork] [--skip-subtrees]
#                      [--otel-version vX.Y.Z] [--dataset-go-version vX.Y.Z]
#
#   --otel-version / --dataset-go-version  target versions (default: the latest
#                                           GitHub release)
#   --skip-subtrees                         skip steps 1 and 2
#
# Environment:
#   REPO_ROOT       repository root (default: parent of this script's directory)
#   GH_TOKEN        used by `gh api` (CI); locally gh's own login is used
#   UPGRADE_SUMMARY append a markdown summary of the upgrade to this file

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"
enable_debug_mode_if_set

ROOT_DIR=${REPO_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}
UPSTREAM_CONTRIB="open-telemetry/opentelemetry-collector-contrib"
FORK_CONTRIB="scalyr/opentelemetry-collector-contrib"
FORK_BRANCH="datasetexporter-latest"

die() {
  echo "ERROR: $*" >&2
  exit 1
}

sync_fork=false
skip_subtrees=false
otel_target=""
dataset_go_target=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --sync-fork) sync_fork=true ;;
    --skip-subtrees) skip_subtrees=true ;;
    --otel-version)
      otel_target="${2:-}"
      shift
      ;;
    --dataset-go-version)
      dataset_go_target="${2:-}"
      shift
      ;;
    -h | --help)
      sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) die "unknown argument '$1' (see --help)" ;;
  esac
  shift
done

version_re='^v[0-9]+\.[0-9]+\.[0-9]+$'
for v in "${otel_target}" "${dataset_go_target}"; do
  [[ -z "${v}" || "${v}" =~ ${version_re} ]] || die "versions must look like v1.2.3, got '${v}'"
done

# latest_release OWNER/REPO : tag of the latest GitHub release.
latest_release() {
  local tag
  tag=$(gh api "repos/$1/releases/latest" --jq .tag_name) || die "cannot read the latest release of $1"
  [[ "${tag}" =~ ${version_re} ]] || die "unexpected latest release tag of $1: '${tag}'"
  echo "${tag}"
}

# Current versions, from the builder config the Dockerfile builds.
builder="${ROOT_DIR}/otelcol-builder.yaml"
[[ -f "${builder}" ]] || die "${builder} not found"
otel_current="v$(sed -nE 's/^ *otelcol_version: *([0-9.]+) *$/\1/p' "${builder}")"
dataset_go_current=$(sed -nE 's#^ *- github.com/scalyr/dataset-go (v[0-9.]+) =>.*#\1#p' "${builder}")
[[ "${otel_current}" =~ ${version_re} ]] || die "no otelcol_version in ${builder}"
[[ "${dataset_go_current}" =~ ${version_re} ]] || die "no 'github.com/scalyr/dataset-go vX.Y.Z =>' replace in ${builder}"

[[ -n "${otel_target}" ]] || otel_target=$(latest_release "${UPSTREAM_CONTRIB}")
[[ -n "${dataset_go_target}" ]] || dataset_go_target=$(latest_release scalyr/dataset-go)
log "OTel: ${otel_current} -> ${otel_target}; dataset-go: ${dataset_go_current} -> ${dataset_go_target}"

cd "${ROOT_DIR}"

# --- 1 + 2: fork and subtrees -------------------------------------------------

if ! ${skip_subtrees}; then
  [[ -z "$(git status --porcelain)" ]] || die "the working tree is not clean; git subtree needs a clean tree"

  # Commits on the fork's branch that upstream main does not have.
  fork_ahead=$(gh api "repos/${UPSTREAM_CONTRIB}/compare/main...${FORK_CONTRIB%%/*}:${FORK_CONTRIB#*/}:${FORK_BRANCH}" \
    --jq .ahead_by) || die "cannot compare ${FORK_CONTRIB}:${FORK_BRANCH} with ${UPSTREAM_CONTRIB}:main"

  if ${sync_fork}; then
    log "Syncing ${FORK_CONTRIB}: main with upstream, then ${FORK_BRANCH}"
    gh api -X POST "repos/${FORK_CONTRIB}/merge-upstream" -f branch=main >/dev/null ||
      die "cannot sync ${FORK_CONTRIB} main with upstream"
    if [[ "${fork_ahead}" == 0 ]]; then
      main_sha=$(gh api "repos/${FORK_CONTRIB}/git/ref/heads/main" --jq .object.sha)
      gh api -X PATCH "repos/${FORK_CONTRIB}/git/refs/heads/${FORK_BRANCH}" -f sha="${main_sha}" >/dev/null ||
        die "cannot fast-forward ${FORK_CONTRIB}:${FORK_BRANCH}"
    else
      die "${FORK_CONTRIB}:${FORK_BRANCH} has ${fork_ahead} commits of its own; merge main into it by hand (README 'How To Upgrade'), then rerun without --sync-fork"
    fi
    contrib_source="https://github.com/${FORK_CONTRIB}.git ${FORK_BRANCH}"
  elif [[ "${fork_ahead}" == 0 ]]; then
    log "${FORK_CONTRIB}:${FORK_BRANCH} has no commits of its own; pulling its subtree from upstream main"
    contrib_source="https://github.com/${UPSTREAM_CONTRIB}.git main"
  else
    echo "WARNING: ${FORK_CONTRIB}:${FORK_BRANCH} has ${fork_ahead} commits of its own and was not synced (no --sync-fork); its subtree may be stale" >&2
    contrib_source="https://github.com/${FORK_CONTRIB}.git ${FORK_BRANCH}"
  fi

  # The subtrees and where they come from (see `make subtrees-pull`).
  while read -r prefix repo ref; do
    log "Pulling subtree ${prefix} from ${repo} ${ref}"
    pull_err=$(mktemp)
    # No rename detection: it pairs files across different subtrees (contrib's
    # .chloggen/x.yaml "renamed to" releases' .chloggen/y.yaml) and turns a
    # clean squash merge into rename/delete conflicts.
    if git -c merge.renames=false subtree pull --prefix "${prefix}" "${repo}" "${ref}" --squash \
      -m "Update subtree ${prefix} from ${repo} ${ref}" 2> >(tee "${pull_err}" >&2); then
      rm -f "${pull_err}"
      continue
    fi
    # A squashed subtree records the upstream commit it was last pulled at; if
    # upstream has since rewritten its history, that commit is gone and pull
    # cannot merge. Re-adding gives the same tree (squash keeps no upstream
    # history anyway). Anything else, e.g. a merge conflict, needs a person.
    if grep -qE 'could not rev-parse split hash|not our ref' "${pull_err}" &&
      [[ -z "$(git status --porcelain)" ]]; then
      echo "WARNING: ${repo} no longer has the commit ${prefix} was last pulled at; re-adding the subtree" >&2
      rm -f "${pull_err}"
      git rm -rq "${prefix}"
      git commit -qm "Remove subtree ${prefix} to re-add it from ${repo} ${ref}"
      git subtree add --prefix "${prefix}" "${repo}" "${ref}" --squash \
        -m "Re-add subtree ${prefix} from ${repo} ${ref}" ||
        die "git subtree add of ${prefix} failed"
      continue
    fi
    rm -f "${pull_err}"
    die "git subtree pull of ${prefix} failed; resolve it by hand (see above)"
  done <<EOF
dataset-go https://github.com/scalyr/dataset-go.git main
opentelemetry-collector-contrib https://github.com/${UPSTREAM_CONTRIB}.git main
opentelemetry-collector-releases https://github.com/open-telemetry/opentelemetry-collector-releases.git main
scalyr-opentelemetry-collector-contrib ${contrib_source}
EOF
fi

# --- 3-5: generated config and versions ---------------------------------------

"${SCRIPT_DIR}/update-builder-config.sh"
if [[ "${otel_current}" != "${otel_target}" ]]; then
  "${SCRIPT_DIR}/update-otel-version.sh" -f "${otel_current}" -t "${otel_target}"
fi
if [[ "${dataset_go_current}" != "${dataset_go_target}" ]]; then
  "${SCRIPT_DIR}/update-dataset-go-version.sh" -f "${dataset_go_current}" -t "${dataset_go_target}"
fi

if [[ -n "${UPGRADE_SUMMARY:-}" ]]; then
  {
    echo "| Component | From | To |"
    echo "| --- | --- | --- |"
    echo "| OpenTelemetry Collector (contrib) | ${otel_current} | ${otel_target} |"
    echo "| dataset-go | ${dataset_go_current} | ${dataset_go_target} |"
    if ! ${skip_subtrees}; then
      echo
      echo "Subtrees pulled; scalyr-opentelemetry-collector-contrib from \`${contrib_source}\`."
    fi
  } >>"${UPGRADE_SUMMARY}"
fi
log "Done: OTel ${otel_target}, dataset-go ${dataset_go_target}"
