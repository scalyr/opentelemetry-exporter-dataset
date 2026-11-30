#!/usr/bin/env bash
#
# Prints the Go versions CI should use, computed at run time so they cannot go
# stale (no generated file to keep in sync with go.mod or the images):
#
#   floor   = <major>.<minor> of the `go` directive in GO_MOD: the datasetexporter
#             module the unit tests build (the root go.mod only holds replaces)
#   primary = .go-version: the Go of the Docker images, which Dependabot keeps
#             current and scripts/sync-versions.sh copies there; every other
#             Go in the repo (setup-go, the dev tools) is this one
#   matrix  = floor + every currently supported Go minor between floor and
#             primary + primary
#
# Versions below the floor are never in the matrix: with GOTOOLCHAIN=local
# (what actions/setup-go sets) they cannot build the module at all. Versions
# above primary are not either: a new Go release enters the matrix when
# Dependabot moves the images to it, so CI never tests a Go the images lack.
#
# Supported releases come from https://go.dev/dl/?mode=json, which lists only
# the currently supported stable releases (the latest two minors). Once
# primary is older than all of them the script fails: the images have fallen
# behind (a stuck Dependabot PR), and the nightly run says so.
#
# Usage:
#   scripts/go-versions.sh           print `primary=...` and `matrix=[...]` lines,
#                                    ready to append to $GITHUB_OUTPUT
#   scripts/go-versions.sh --json    print {"matrix": [...], "primary": "..."}
#
# Environment (mainly for tests):
#   REPO_ROOT    repository root (default: parent of this script's directory)
#   GO_VERSION_FILE  file holding primary (default: REPO_ROOT/.go-version)
#   GO_MOD       go.mod that sets the floor (default: REPO_ROOT/
#                scalyr-opentelemetry-collector-contrib/exporter/datasetexporter/go.mod)
#   GO_DL_JSON   read the release list from this file instead of go.dev
#   GO_DL_URL    release list URL (default: https://go.dev/dl/?mode=json)

set -euo pipefail

repo_root=${REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
go_version_file=${GO_VERSION_FILE:-${repo_root}/.go-version}
gomod=${GO_MOD:-${repo_root}/scalyr-opentelemetry-collector-contrib/exporter/datasetexporter/go.mod}
dl_url=${GO_DL_URL:-https://go.dev/dl/?mode=json}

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

[[ -f "${gomod}" ]] || die "${gomod} not found"
full=$(grep -E '^go [0-9]+\.[0-9]+' "${gomod}" | head -n1 | awk '{print $2}' || true)
[[ -n "${full}" ]] || die "could not parse go version from ${gomod}"
major=${full%%.*}
rest=${full#*.}
floor="${major}.${rest%%.*}"

if [[ -n "${GO_DL_JSON:-}" ]]; then
  releases=$(cat "${GO_DL_JSON}") || die "cannot read ${GO_DL_JSON}"
else
  releases=$(curl -fsSL --retry 3 "${dl_url}") || die "cannot fetch supported Go releases from ${dl_url}"
fi

supported=$(echo "${releases}" |
  jq -r '.[] | select(.stable == true) | .version' 2>/dev/null |
  sed -nE 's/^go([0-9]+\.[0-9]+).*/\1/p' | sort -V -u) ||
  die "cannot parse the Go release list (expected the JSON from ${dl_url})"
[[ -n "${supported}" ]] || die "the Go release list contains no stable releases"

[[ -f "${go_version_file}" ]] || die "${go_version_file} not found (scripts/sync-versions.sh writes it)"
primary=$(tr -d '[:space:]' <"${go_version_file}")
[[ "${primary}" =~ ^[0-9]+\.[0-9]+$ ]] || die "${go_version_file} must hold <major>.<minor>, got '${primary}'"
version_ge "${primary}" "${floor}" || die "Go ${primary} (${go_version_file}) is older than the go.mod floor ${floor}"
oldest_supported=$(head -n1 <<<"${supported}")
version_ge "${primary}" "${oldest_supported}" ||
  die "Go ${primary} (${go_version_file}, from the Docker images) is no longer supported (supported: $(paste -sd, - <<<"${supported}")); merge the Dependabot docker update"

versions=("${floor}" "${primary}")
while read -r v; do
  if version_ge "${v}" "${floor}" && version_ge "${primary}" "${v}"; then versions+=("${v}"); fi
done <<<"${supported}"
matrix=$(printf '%s\n' "${versions[@]}" | sort -V -u | jq -R . | jq -sc .)

if [[ "${format}" == "json" ]]; then
  jq -nS --arg p "${primary}" --argjson m "${matrix}" '{primary: $p, matrix: $m}'
else
  echo "primary=${primary}"
  echo "matrix=${matrix}"
fi
