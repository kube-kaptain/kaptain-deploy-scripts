#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for lib/exit-codes.bash, and for the rule that our own scripts exit
# with one of its names and never with a bare number.

load test_helper

# What the import of the shared scripts last brought in, one path per line
# under the scripts dir. Written by .github/bin/resolve-shared-scripts-dependency.bash.
SHARED_SCRIPTS_FILES="${SHARED_SCRIPTS_FILES:-/kd/state/KaptainSharedScriptsFiles}"

# Our own scripts and libraries: everything but what is imported from the
# shared scripts, and bootstrap, which is run by hand
our_scripts() {
  local file
  for file in "${SCRIPTS_DIR}"/* "${SCRIPTS_DIR}"/lib/*.bash; do
    [[ -f "${file}" ]] || continue
    case "${file#"${SCRIPTS_DIR}/"}" in
      bootstrap | lib/exit-codes.bash)
        continue
        ;;
    esac
    if grep -qxF -- "${file#"${SCRIPTS_DIR}/"}" "${SHARED_SCRIPTS_FILES}"; then
      continue
    fi
    echo "${file}"
  done
}

# The names that stand for one failure each, not the ends of the range or the
# two that are not deployment failures
deployment_names() {
  compgen -A variable EXIT_ | grep -vE '^EXIT_(INTERNAL|INTERRUPTED|DEPLOYMENT_FIRST|DEPLOYMENT_LAST)$'
}

@test "exit codes: the list of imported scripts is there, and names scripts that are" {
  [ -s "${SHARED_SCRIPTS_FILES}" ]
  local listed
  local found=0
  while IFS= read -r listed; do
    [ -f "${SCRIPTS_DIR}/${listed}" ] || { echo "${listed} is listed and not there"; false; }
    found=$((found + 1))
  done < "${SHARED_SCRIPTS_FILES}"
  [ "${found}" -gt 0 ]
}

@test "exit codes: no script of ours exits with a bare number" {
  local scripts
  mapfile -t scripts < <(our_scripts)
  [ "${#scripts[@]}" -gt 40 ]
  # exit 0 is success, and return 0 or 1 a function saying yes or no
  run bash -c 'grep -nE "(^|[;&|{[:space:]])(exit|return|fails_with)[[:space:]]+[0-9]+" "$@" | grep -vE ":[0-9]+:[[:space:]]*#" | grep -vE "(exit|return) 0[[:space:]]*$|return 1[[:space:]]*$"' -- "${scripts[@]}"
  echo "$output"
  [ -z "$output" ]
}

@test "exit codes: every name a script of ours uses is one the file gives" {
  # shellcheck source=src/scripts/lib/exit-codes.bash
  source "${SCRIPTS_DIR}/lib/exit-codes.bash"
  local scripts
  mapfile -t scripts < <(our_scripts)
  local name
  local used=0
  while IFS= read -r name; do
    used=$((used + 1))
    [ -n "${!name:-}" ] || { echo "${name} is used and not given"; false; }
  done < <(grep -ohE '\{EXIT_[A-Z_]+\}' "${scripts[@]}" | tr -d '{}' | LC_ALL=C sort -u)
  [ "${used}" -gt 20 ]
}

@test "exit codes: every script of ours that uses a name reads the file that gives it" {
  local script
  while IFS= read -r script; do
    grep -q '{EXIT_[A-Z_]' "${script}" || continue
    grep -qF 'lib/exit-codes.bash' "${script}" || { echo "${script} uses a name without sourcing the file"; false; }
  done < <(our_scripts)
}

@test "exit codes: 42 is the one for our own side being broken" {
  source "${SCRIPTS_DIR}/lib/exit-codes.bash"
  [ "${EXIT_INTERNAL}" -eq 42 ]
}

@test "exit codes: every deployment failure is in 5 to 125 and is not 42" {
  source "${SCRIPTS_DIR}/lib/exit-codes.bash"
  local name
  while IFS= read -r name; do
    [ "${!name}" -ge 5 ] || { echo "${name} is ${!name}"; false; }
    [ "${!name}" -le 125 ] || { echo "${name} is ${!name}"; false; }
    [ "${!name}" -ne 42 ] || { echo "${name} is ${!name}"; false; }
  done < <(deployment_names)
}

@test "exit codes: no two deployment failures share a code" {
  source "${SCRIPTS_DIR}/lib/exit-codes.bash"
  local name
  local codes=""
  while IFS= read -r name; do
    [[ "${codes}" != *",${!name},"* ]] || { echo "${name} shares ${!name}"; false; }
    codes+=",${!name},"
  done < <(deployment_names)
}

@test "exit codes: the range deploy reports as a deployment error runs from the lowest in use to the highest" {
  source "${SCRIPTS_DIR}/lib/exit-codes.bash"
  local name
  local lowest=126
  local highest=0
  while IFS= read -r name; do
    if [[ "${!name}" -lt "${lowest}" ]]; then lowest="${!name}"; fi
    if [[ "${!name}" -gt "${highest}" ]]; then highest="${!name}"; fi
  done < <(deployment_names)
  [ "${EXIT_DEPLOYMENT_FIRST}" -eq "${lowest}" ]
  [ "${EXIT_DEPLOYMENT_LAST}" -eq "${highest}" ]
}
