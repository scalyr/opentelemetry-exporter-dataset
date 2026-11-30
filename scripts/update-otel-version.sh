#!/usr/bin/env bash
#
# Replaces the otel version in the files that pin it (literal string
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
      echo "Script for updating otel version in configs"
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
  echo "Example: $0 -f v0.83.0 -t v0.102.1"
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

log "Updating otel versions in files from ${FROM_VERSION} to ${TO_VERSION}"

replace_version "${ROOT_DIR}/Dockerfile" "${FROM_VERSION}" "${TO_VERSION}"
replace_version "${ROOT_DIR}/Dockerfile.contrib_datasetexporter_latest" "${FROM_VERSION}" "${TO_VERSION}"
replace_version "${ROOT_DIR}/otelcol-builder.datasetexporter-latest.yaml" "${FROM_VERSION}" "${TO_VERSION}"
replace_version "${ROOT_DIR}/otelcol-builder.yaml" "${FROM_VERSION}" "${TO_VERSION}"

# The OCB builder that `make exporter-normal-build` runs (scripts/go-tool.sh).
builder_version="v${TO_VERSION#v}"
log "Updating go.opentelemetry.io/collector/cmd/builder in tools/go.mod to ${builder_version}"
go -C "${ROOT_DIR}/tools" get "go.opentelemetry.io/collector/cmd/builder@${builder_version}"
go -C "${ROOT_DIR}/tools" mod tidy
