#!/usr/bin/env bash

# This file contains common utility function and environment variables which are sourced and
# available to all the test scripts.

function log() {
  echo "$( gdate -Is 2> /dev/null || date -Is ) $*";
}

function enable_debug_mode_if_set() {
  DEBUG="${DEBUG:-"0"}"

  if [ "${DEBUG}" -eq "1" ]; then
    echo "DEBUG environment variable is set, enabling debug mode"
    set -x
  fi
}

# replace_version FILE FROM TO : replaces every literal FROM with TO in FILE
# (a leading "v" is dropped from both, so v0.1.0 and 0.1.0 are equivalent).
# Literal, not a regex, so the dots in a version match only dots; works with
# GNU and BSD tools alike.
function replace_version() {
  local file="$1" from="${2#v}" to="${3#v}" content
  if [[ ! -f "${file}" ]]; then
    echo "ERROR: ${file} does not exist" >&2
    return 1
  fi
  content=$(<"${file}")
  # The replacement stays unquoted: bash 3.2 (macOS) would keep the quotes.
  printf '%s\n' "${content//"${from}"/${to}}" >"${file}"
  echo "Updated ${file}: ${from} -> ${to}"
}
