#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for validate-clean-up-exclusions: the files naming the kinds clean up
# never looks at are checked before a deploy does anything.

load test_helper

setup() {
  setup_test_dirs
  install_mock_notify
  export CLEAN_UP_EXCLUDED_KINDS_DIR="${TEST_RUN_BASE}/excluded-kinds"
  mkdir -p "${CLEAN_UP_EXCLUDED_KINDS_DIR}"
}

teardown() {
  teardown_test_dirs
}

# A file in the dir: its name, then its lines
exclusions() {
  local name="$1"
  shift
  printf '%s\n' "$@" > "${CLEAN_UP_EXCLUDED_KINDS_DIR}/${name}"
}

@test "validate-clean-up-exclusions passes the file that ships" {
  unset CLEAN_UP_EXCLUDED_KINDS_DIR
  run validate-clean-up-exclusions
  [ "$status" -eq 0 ]
  grep -qF "Validated 1 file(s) naming 5 kind(s) clean up never looks at" "${TEST_RUN_BASE}/work/container.log"
}

@test "validate-clean-up-exclusions passes kinds, globs, comments and blank lines, across several files" {
  exclusions default.txt "# generated" "" "Event||only ever generated" "Lease|coordination.k8s.io|only ever generated"
  exclusions ours.txt "*|*cert-manager.io|managed by cert-manager" "Widget?|example.org|ours to keep"
  run validate-clean-up-exclusions
  [ "$status" -eq 0 ]
  grep -qF "Validated 2 file(s) naming 4 kind(s) clean up never looks at" "${TEST_RUN_BASE}/work/container.log"
}

@test "validate-clean-up-exclusions reads a last line that has no newline after it" {
  printf 'Event||only ever generated\nEvent||said twice' > "${CLEAN_UP_EXCLUDED_KINDS_DIR}/default.txt"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"default.txt line 2: Event| is already named at default.txt line 1"* ]]
}

@test "validate-clean-up-exclusions fails when the dir is not there" {
  rmdir "${CLEAN_UP_EXCLUDED_KINDS_DIR}"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"The dir of kinds clean up never looks at does not exist"* ]]
}

@test "validate-clean-up-exclusions fails when the dir holds no .txt file" {
  touch "${CLEAN_UP_EXCLUDED_KINDS_DIR}/notes.md"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"holds no .txt file"* ]]
}

@test "validate-clean-up-exclusions fails a line that does not have exactly three fields" {
  exclusions default.txt "Event|only ever generated" "Lease|coordination.k8s.io|only|ever generated" "Endpoints"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files of kinds clean up never looks at: 3"* ]]
  [[ "$output" == *"  - default.txt line 1: not <kind>|<api group>|<reason>: Event|only ever generated"* ]]
  [[ "$output" == *"  - default.txt line 2: not <kind>|<api group>|<reason>: Lease|coordination.k8s.io|only|ever generated"* ]]
  [[ "$output" == *"  - default.txt line 3: not <kind>|<api group>|<reason>: Endpoints"* ]]
}

@test "validate-clean-up-exclusions fails a kind or an API group that is not one" {
  exclusions default.txt "Not A Kind||spaces" "|example.org|no kind" "Widget|Example.Org|capitals" "Widget|example org|a space"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: not a kind name or a glob of one: 'Not A Kind'"* ]]
  [[ "$output" == *"line 2: not a kind name or a glob of one: ''"* ]]
  [[ "$output" == *"line 3: not an API group or a glob of one: 'Example.Org'"* ]]
  [[ "$output" == *"line 4: not an API group or a glob of one: 'example org'"* ]]
}

@test "validate-clean-up-exclusions fails a line that would exclude every kind" {
  exclusions default.txt "*||everything in the core group" "*|*|everything" "??*|*|everything again" "*|example.org|a whole group, which is fine"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files of kinds clean up never looks at: 3"* ]]
  [[ "$output" == *"line 1: would exclude every kind: *|"* ]]
  [[ "$output" == *"line 2: would exclude every kind: *|*"* ]]
  [[ "$output" == *"line 3: would exclude every kind: ??*|*"* ]]
}

@test "validate-clean-up-exclusions fails a line with no reason" {
  exclusions default.txt "Event||"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: no reason given for Event|"* ]]
}

@test "validate-clean-up-exclusions fails a kind named twice, in one file or across two" {
  exclusions default.txt "Event||only ever generated" "Lease|coordination.k8s.io|only ever generated" "Event||again"
  exclusions ours.txt "Lease|coordination.k8s.io|ours too"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"default.txt line 3: Event| is already named at default.txt line 1"* ]]
  [[ "$output" == *"ours.txt line 1: Lease|coordination.k8s.io is already named at default.txt line 2"* ]]
}

@test "validate-clean-up-exclusions fails each of the kinds clean up decides about itself" {
  exclusions default.txt "ConfigMap||ours" "Secret||ours" "Job|batch|ours" "Namespace||ours" "CustomResourceDefinition|apiextensions.k8s.io|ours"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files of kinds clean up never looks at: 5"* ]]
  [[ "$output" == *"line 1: ConfigMap is decided by clean up itself and cannot be named here"* ]]
  [[ "$output" == *"line 5: CustomResourceDefinition is decided by clean up itself and cannot be named here"* ]]
}

@test "validate-clean-up-exclusions lets through a kind of that name in another API group" {
  exclusions default.txt "Job|batch.volcano.sh|a different Job"
  run validate-clean-up-exclusions
  [ "$status" -eq 0 ]
}
