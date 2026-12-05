#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the validate-tooling script.
# This should be the first test run - validates the base image has required tools.

teardown() {
  if [[ -n "${STAND_IN_BIN:-}" ]]; then
    rm -r "${STAND_IN_BIN}"
  fi
}

# Put an age first on the path that runs the given line, in place of the
# image's own
stand_in_age() {
  STAND_IN_BIN="$(mktemp -d)"
  printf '#!/usr/bin/env bash\n%s\n' "$1" > "${STAND_IN_BIN}/age"
  chmod +x "${STAND_IN_BIN}/age"
  PATH="${STAND_IN_BIN}:${PATH}"
}

@test "validate-tooling passes on valid base image" {
  run validate-tooling
  [ "$status" -eq 0 ]
  [[ "$output" == *"0 failed"* ]]
}

@test "validate-tooling accepts a later age 1.4 patch" {
  stand_in_age 'echo v1.4.12'

  run validate-tooling

  [ "$status" -eq 0 ]
  [[ "$output" == *"OK: age v1.4.12"* ]]
  [[ "$output" == *"0 failed"* ]]
}

@test "validate-tooling refuses an age older than 1.4" {
  stand_in_age 'echo v1.3.1'

  run validate-tooling

  [ "$status" -eq 43 ]
  [[ "$output" == *"FAIL: age v1.3.1 (v1.4.x required)"* ]]
  [[ "$output" == *"1 failed"* ]]
}

@test "validate-tooling refuses an age newer than 1.4" {
  stand_in_age 'echo v1.5.0'

  run validate-tooling

  [ "$status" -eq 43 ]
  [[ "$output" == *"FAIL: age v1.5.0 (v1.4.x required)"* ]]
  [[ "$output" == *"1 failed"* ]]
}

@test "validate-tooling refuses an age that cannot report its version" {
  stand_in_age 'exit 1'

  run validate-tooling

  [ "$status" -eq 43 ]
  [[ "$output" == *"FAIL: age unknown (v1.4.x required)"* ]]
  [[ "$output" == *"1 failed"* ]]
}
