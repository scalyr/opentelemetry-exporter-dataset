#!/usr/bin/env bash
#
# Replaces the dataset-go version in the files that pin it (literal string
# replacement; see replace_version in common.sh). Used by scripts/upgrade.sh.
#
# Usage: $0 -f <from_version> -t <to_version>
#
# Environment:
#   REPO_ROOT  repository root (default: parent of this script's directory)

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/common.sh"
enable_debug_mode_if_set

ROOT_DIR=${REPO_ROOT:-$(cd "${SCRIPT_DIR}/.." && pwd)}

FROM_VERSION=""
TO_VERSION=""

while [[ $# -gt 0 ]]; do
  case $1 in
    -f|--from)
      FROM_VERSION="$2"
      shift # past argument
      shift # past value
      ;;
    -t|--to)
      TO_VERSION="$2"
      shift # past argument
      shift # past value
      ;;

    -h|--help)
      echo "Script for updating dataset-go version in configs"
      exit 0
      ;;
    *)
      echo "Unknown option $1"
      exit 1
      ;;
  esac
done

function usage() {
  echo "Usage: $0 -f <from_version> -t <to_version>"
  echo "Updates version in the files from <from_version> to <to_version>"
  echo "Example: $0 -f v0.18.0 -t v0.20.0"
}

if [[ -z "${FROM_VERSION}" ]]; then
  echo "Missing from version - specify with -f"
  usage
  exit 1
fi

if [[ -z "${TO_VERSION}" ]]; then
  echo "Missing to version - specify with -t"
  usage
  exit 1
fi

log "Updating dataset-go versions in files from ${FROM_VERSION} to ${TO_VERSION}"

replace_version "${ROOT_DIR}/otelcol-builder.datasetexporter-latest.yaml" "${FROM_VERSION}" "${TO_VERSION}"
replace_version "${ROOT_DIR}/otelcol-builder.yaml" "${FROM_VERSION}" "${TO_VERSION}"
