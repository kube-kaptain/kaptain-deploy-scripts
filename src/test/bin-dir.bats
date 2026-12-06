#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for where the scripts find what is theirs: their libraries, plugins
# and data are under bin in the base path, /kd/bin unless RUN_BASE_PATH says
# otherwise, and no script works out where it is itself.

load test_helper

# What the import of the shared scripts last brought in, one path per line
# under the scripts dir. Those are the build's as much as ours and are left to
# find their own way.
SHARED_SCRIPTS_FILES="${SHARED_SCRIPTS_FILES:-/kd/state/KaptainSharedScriptsFiles}"

setup() {
  setup_test_dirs
}

teardown() {
  teardown_test_dirs
}

@test "bin dir: a script reads its libraries from bin under the base path it is given" {
  # A base path whose bin is a copy of the scripts with one thing different:
  # the code for our own side being broken
  local base
  base="$(mktemp -d)"
  cp -R "${SCRIPTS_DIR}" "${base}/bin"
  sed -i 's/^EXIT_INTERNAL=42$/EXIT_INTERNAL=99/' "${base}/bin/lib/exit-codes.bash"

  # log with nothing to say is called wrongly, and exits with that code
  RUN_BASE_PATH="${base}" run "${base}/bin/log"
  [ "$status" -eq 99 ]
  rm -rf "${base}"
}

@test "bin dir: with no base path given it is /kd/bin" {
  [ -f /kd/bin/lib/exit-codes.bash ]
  run env -u RUN_BASE_PATH /kd/bin/log
  [ "$status" -eq 42 ]
}

@test "bin dir: a script fails, loudly, when there is no bin under the base path" {
  local base
  base="$(mktemp -d)"
  RUN_BASE_PATH="${base}" run "${SCRIPTS_DIR}/log" "a message"
  [ "$status" -ne 0 ]
  [[ "$output" == *"${base}/bin/lib/exit-codes.bash"* ]]
  rmdir "${base}"
}

@test "bin dir: no script of ours works out where it is" {
  local file relative
  local looked_at=0
  while IFS= read -r file; do
    relative="${file#"${SCRIPTS_DIR}/"}"
    if grep -qxF -- "${relative}" "${SHARED_SCRIPTS_FILES}"; then
      continue
    fi
    looked_at=$((looked_at + 1))
    # Its own path, which is all a script could work it out from
    run grep -nF 'BASH_SOURCE[0]' "${file}"
    [ "$status" -eq 1 ] || { echo "${relative}: ${output}"; false; }
  done < <(find "${SCRIPTS_DIR}/" -type f ! -name '*.md' ! -name '*.txt' | LC_ALL=C sort)
  [ "${looked_at}" -gt 60 ]
}
