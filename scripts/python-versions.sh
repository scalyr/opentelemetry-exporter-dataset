#!/usr/bin/env bash
#
# Prints the Python versions CI should use, computed at run time so they
# cannot go stale; the Python counterpart of scripts/go-versions.sh:
#
#   floor   = <major>.<minor> of `requires-python = ">=X.Y"`, which every uv
#             project (PYTHON_PROJECTS) must declare identically; their
#             .python-version files and Dockerfiles pin the same version
#             (scripts/install-dev-tools_test.sh checks that)
#   matrix  = floor + every currently supported Python minor that is >= floor
#   primary = highest entry of matrix (used by single-version jobs)
#
# Supported releases come from https://peps.python.org/api/release-cycle.json,
# the release-cycle data the Python developer guide publishes: a minor is
# supported while its status is "bugfix" or "security". A new Python release
# therefore enters the matrix on the next CI run, nightly at the latest.
#
# Unlike Go, an old floor is an error, not just a short matrix: once the floor
# reaches end of life this script fails (naming the date), so the nightly run
# turns red until requires-python is raised.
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

# version_ge A B: true when version A >= version B (dotted numeric).
version_ge() {
  [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" == "$2" ]]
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

versions=("${floor}")
while read -r v; do
  if version_ge "${v}" "${floor}"; then versions+=("${v}"); fi
done <<<"${supported}"
matrix=$(printf '%s\n' "${versions[@]}" | sort -V -u | jq -R . | jq -sc .)
primary=$(echo "${matrix}" | jq -r '.[-1]')

if [[ "${format}" == "json" ]]; then
  jq -nS --arg p "${primary}" --argjson m "${matrix}" '{primary: $p, matrix: $m}'
else
  echo "primary=${primary}"
  echo "matrix=${matrix}"
fi
