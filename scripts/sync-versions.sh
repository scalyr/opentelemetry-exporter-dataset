#!/usr/bin/env bash
#
# Makes every place that names the Python or Go version agree with the Docker
# images, which are the source of truth because Dependabot keeps them current
# (it cannot edit the other files; .github/workflows/dependabot-sync-versions.yaml
# runs this script on its Docker PRs):
#
#   Python X.Y  from `FROM python:X.Y-...` in PYTHON_DOCKERFILES (must agree)
#     -> .python-version and requires-python = ">=X.Y" of every uv project
#        (PYTHON_PROJECTS), then `uv lock` there; CI's setup-python and uv,
#        ruff's target and scripts/python-versions.sh all read those files
#   Go X.Y      from `FROM golang:X.Y...` in GO_DOCKERFILES (must agree)
#     -> .go-version, which CI's setup-go and scripts/go-versions.sh read
#
# Usage:
#   scripts/sync-versions.sh          rewrite the files that disagree, re-lock
#   scripts/sync-versions.sh --check  change nothing; list what disagrees and
#                                     exit 1 if anything does
#
# Environment (mainly for tests):
#   REPO_ROOT           repository root (default: parent of this script's directory)
#   PYTHON_DOCKERFILES  default: "dummy-server/Dockerfile logs-generator/Dockerfile"
#   GO_DOCKERFILES      default: "Dockerfile Dockerfile.contrib_datasetexporter_latest"
#   PYTHON_PROJECTS     default: ". dummy-server logs-generator"

set -euo pipefail

repo_root=${REPO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python_dockerfiles=${PYTHON_DOCKERFILES-dummy-server/Dockerfile logs-generator/Dockerfile}
go_dockerfiles=${GO_DOCKERFILES-Dockerfile Dockerfile.contrib_datasetexporter_latest}
projects=${PYTHON_PROJECTS-. dummy-server logs-generator}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

check=false
for arg in "$@"; do
  case "${arg}" in
    --check) check=true ;;
    *) die "unknown argument '${arg}' (expected --check)" ;;
  esac
done

# image_version IMAGE FILES... : the X.Y tag of IMAGE, identical in every file.
image_version() {
  local image="$1" file version found=""
  shift
  [[ $# -gt 0 ]] || die "no Dockerfiles given for ${image}"
  for file in "$@"; do
    [[ -f "${repo_root}/${file}" ]] || die "${file} not found"
    version=$(sed -nE "s#^FROM( --platform=[^ ]+)? ${image}:([0-9]+\.[0-9]+)([-@ ].*)?\$#\2#p" \
      "${repo_root}/${file}" | sort -u)
    [[ -n "${version}" ]] || die "${file} has no 'FROM ${image}:X.Y' line"
    [[ "$(wc -l <<<"${version}")" == 1 ]] || die "${file} uses several ${image} versions: $(paste -sd, - <<<"${version}")"
    if [[ -z "${found}" ]]; then
      found=${version}
      found_in=${file}
    elif [[ "${version}" != "${found}" ]]; then
      die "${image}:${found} in ${found_in} but ${image}:${version} in ${file}; the images must agree"
    fi
  done
  echo "${found}"
}

python=$(image_version python ${python_dockerfiles})
go=$(image_version golang ${go_dockerfiles})

stale=()
# want FILE CURRENT DESIRED : records a mismatch; rewrites unless --check.
want() {
  if [[ "$2" != "$3" ]]; then
    stale+=("$1: '$2' should be '$3'")
    return 0
  fi
  return 1
}

for project in ${projects}; do
  dir="${repo_root}/${project}"
  [[ -f "${dir}/pyproject.toml" ]] || die "${project}/pyproject.toml not found"

  current=$(cat "${dir}/.python-version" 2>/dev/null || true)
  if want "${project}/.python-version" "${current}" "${python}" && ! ${check}; then
    echo "${python}" >"${dir}/.python-version"
  fi

  line=$(grep -E '^requires-python *=' "${dir}/pyproject.toml" || true)
  [[ -n "${line}" ]] || die "${project}/pyproject.toml has no requires-python"
  if want "${project}/pyproject.toml requires-python" "${line}" "requires-python = \">=${python}\"" && ! ${check}; then
    sed -i.bak -E "s/^requires-python *=.*/requires-python = \">=${python}\"/" "${dir}/pyproject.toml"
    rm -f "${dir}/pyproject.toml.bak"
  fi

  # Last, so it sees the rewritten pyproject.toml. --check never edits.
  if ${check}; then
    if ! (cd "${dir}" && uv lock --check --quiet 2>/dev/null); then
      stale+=("${project}/uv.lock: out of date with its pyproject.toml")
    fi
  else
    (cd "${dir}" && uv lock --quiet)
  fi
done

current=$(cat "${repo_root}/.go-version" 2>/dev/null || true)
if want ".go-version" "${current}" "${go}" && ! ${check}; then
  echo "${go}" >"${repo_root}/.go-version"
fi

if ${check}; then
  if [[ ${#stale[@]} -gt 0 ]]; then
    echo "Out of sync with the Docker images (python ${python}, golang ${go}); run scripts/sync-versions.sh:" >&2
    printf '  %s\n' "${stale[@]}" >&2
    exit 1
  fi
  echo "In sync with the Docker images: python ${python}, golang ${go}"
else
  echo "Synced to the Docker images: python ${python}, golang ${go}"
  if [[ ${#stale[@]} -gt 0 ]]; then printf '  updated %s\n' "${stale[@]}"; fi
fi
