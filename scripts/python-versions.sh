#!/usr/bin/env bash
#
# Prints the Python version CI should use, and checks it is still supported;
# the Python counterpart of scripts/go-versions.sh:
#
#   floor   = <major>.<minor> of `requires-python = ">=X.Y"`, which every uv
#             project (PYTHON_PROJECTS) must declare identically
#   primary = floor; matrix = [floor]
#
# One Python everywhere: scripts/sync-versions.sh copies the version of the
# Docker images' python tag (which Dependabot keeps current) into
# requires-python and .python-version, so floor is the images' Python. There
# is no wider matrix: CI never tests a Python the images do not run.
#
# Supported releases come from https://peps.python.org/api/release-cycle.json,
# the release-cycle data the Python developer guide publishes: a minor is
# supported while its status is "bugfix" or "security". Once the floor reaches
# end of life this script fails (naming the date), so the nightly run turns
# red: the images have fallen behind (a stuck Dependabot PR).
#
# Usage:
#   scripts/python-versions.sh         print `primary=...` and `matrix=[...]`
#                                      lines, ready to append to $GITHUB_OUTPUT
#   scripts/python-versions.sh --json  print {"matrix": [...], "primary": "..."}
#
# Environment (mainly for tests):
#   REPO_ROOT         repository root (default: parent of this script's directory)
#   PYTHON_PROJECTS   uv project directories, relative to REPO_ROOT
#                     (default: ". dummy-server logs-generator")
#   PY_RELEASES_JSON  read the release cycle from this file instead of the URL
#   PY_RELEASES_URL   release cycle URL
#                     (default: https://peps.python.org/api/release-cycle.json)

set -euo pipefail

repo_root=${REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
# `-`, not `:-`: an empty PYTHON_PROJECTS is an error, not the default.
projects=${PYTHON_PROJECTS-. dummy-server logs-generator}
releases_url=${PY_RELEASES_URL:-https://peps.python.org/api/release-cycle.json}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

format=output
for arg in "$@"; do
  case "${arg}" in
    --json) format=json ;;
    *) die "unknown argument '${arg}' (expected --json)" ;;
  esac
done

floor=""
for project in ${projects}; do
  pyproject="${repo_root}/${project}/pyproject.toml"
  [[ -f "${pyproject}" ]] || die "${pyproject} not found"
  full=$(sed -nE 's/^requires-python *= *">= *([0-9]+\.[0-9]+)(\.[0-9]+)?"$/\1/p' "${pyproject}" | head -n1)
  [[ -n "${full}" ]] || die "could not parse requires-python = \">=X.Y\" from ${pyproject}"
  if [[ -z "${floor}" ]]; then
    floor=${full}
    floor_from=${pyproject}
  elif [[ "${full}" != "${floor}" ]]; then
    die "requires-python differs: >=${floor} in ${floor_from}, >=${full} in ${pyproject}; use one Python everywhere"
  fi
done
[[ -n "${floor}" ]] || die "PYTHON_PROJECTS is empty"

if [[ -n "${PY_RELEASES_JSON:-}" ]]; then
  releases=$(cat "${PY_RELEASES_JSON}") || die "cannot read ${PY_RELEASES_JSON}"
else
  releases=$(curl -fsSL --retry 3 "${releases_url}") || die "cannot fetch the Python release cycle from ${releases_url}"
fi

keys=$(echo "${releases}" |
  jq -r 'to_entries[] | select(.value.status == "bugfix" or .value.status == "security") | .key' 2>/dev/null) ||
  die "cannot parse the Python release cycle (expected the JSON from ${releases_url})"
supported=$(grep -E '^[0-9]+\.[0-9]+$' <<<"${keys}" | sort -V -u || true)
[[ -n "${supported}" ]] || die "the Python release cycle lists no supported releases"

floor_status=$(echo "${releases}" | jq -r --arg v "${floor}" '.[$v].status // empty')
if [[ "${floor_status}" == "end-of-life" ]]; then
  eol=$(echo "${releases}" | jq -r --arg v "${floor}" '.[$v].end_of_life // "an unknown date"')
  die "Python ${floor} (requires-python in ${floor_from}) reached end of life on ${eol}; raise it to a supported version: $(echo "${supported}" | paste -sd, -)"
fi

primary=${floor}
matrix=$(jq -cn --arg v "${floor}" '[$v]')

if [[ "${format}" == "json" ]]; then
  jq -nS --arg p "${primary}" --argjson m "${matrix}" '{primary: $p, matrix: $m}'
else
  echo "primary=${primary}"
  echo "matrix=${matrix}"
fi
