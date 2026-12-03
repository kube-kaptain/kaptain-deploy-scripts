#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for validate-clean-up-exclusions: the files naming what clean up never
# touches, kinds in one dir and resources in another, are checked before a
# deploy does anything.

load test_helper

setup() {
  setup_test_dirs
  install_mock_notify
  # Both dirs are the test's own, each starting as what ships
  export CLEAN_UP_EXCLUDED_KINDS_DIR="${TEST_RUN_BASE}/excluded-kinds"
  export CLEAN_UP_EXCLUDED_RESOURCES_DIR="${TEST_RUN_BASE}/excluded-resources"
  mkdir -p "${CLEAN_UP_EXCLUDED_KINDS_DIR}" "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}"
  cp "${SCRIPTS_DIR}/data/clean-up-excluded-kinds/default.txt" "${CLEAN_UP_EXCLUDED_KINDS_DIR}/"
  cp "${SCRIPTS_DIR}/data/clean-up-excluded-resources/default.txt" "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}/"
}

teardown() {
  teardown_test_dirs
}

# A file of kinds, or of resources: its name, then its lines
kinds() {
  local name="$1"
  shift
  printf '%s\n' "$@" > "${CLEAN_UP_EXCLUDED_KINDS_DIR}/${name}"
}

resources() {
  local name="$1"
  shift
  printf '%s\n' "$@" > "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}/${name}"
}

# Both dirs

@test "validate-clean-up-exclusions passes the files that ship" {
  unset CLEAN_UP_EXCLUDED_KINDS_DIR CLEAN_UP_EXCLUDED_RESOURCES_DIR
  run validate-clean-up-exclusions
  [ "$status" -eq 0 ]
  grep -qF "Validated 2 file(s) with 10 line(s) naming what clean up never touches" "${TEST_RUN_BASE}/work/container.log"
}

@test "validate-clean-up-exclusions fails when either dir is not there, saying which" {
  rm -rf "${CLEAN_UP_EXCLUDED_KINDS_DIR}" "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"The dir of kinds clean up never looks at does not exist: ${CLEAN_UP_EXCLUDED_KINDS_DIR}"* ]]
  [[ "$output" == *"The dir of resources clean up never removes does not exist: ${CLEAN_UP_EXCLUDED_RESOURCES_DIR}"* ]]
}

@test "validate-clean-up-exclusions fails when a dir holds no .txt file" {
  rm "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}/default.txt"
  touch "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}/notes.md"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"The dir of resources clean up never removes holds no .txt file"* ]]
}

@test "validate-clean-up-exclusions reports the problems in both dirs before failing" {
  kinds default.txt "Secret||ours"
  resources default.txt "ServiceAccount||called|default|every namespace has one"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files naming what clean up never touches: 2"* ]]
  [[ "$output" == *"excluded-kinds/default.txt line 1: Secret is decided by clean up itself and cannot be named here"* ]]
  [[ "$output" == *"excluded-resources/default.txt line 1: not name, type, label or annotation: 'called'"* ]]
}

@test "validate-clean-up-exclusions reads a last line that has no newline after it" {
  printf 'Event||only ever generated\nEvent||said twice' > "${CLEAN_UP_EXCLUDED_KINDS_DIR}/default.txt"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"default.txt line 2: already said at excluded-kinds/default.txt line 1: Event|"* ]]
}

# Kinds never looked at

@test "validate-clean-up-exclusions passes kinds, globs, comments and blank lines, across several files" {
  kinds default.txt "# generated" "" "Event||only ever generated" "Lease|coordination.k8s.io|only ever generated"
  kinds ours.txt "*|*cert-manager.io|managed by cert-manager" "Widget?|example.org|ours to keep"
  run validate-clean-up-exclusions
  [ "$status" -eq 0 ]
  grep -qF "Validated 3 file(s) with 9 line(s) naming what clean up never touches" "${TEST_RUN_BASE}/work/container.log"
}

@test "validate-clean-up-exclusions fails a kinds line that does not have exactly three fields" {
  kinds default.txt "Event|only ever generated" "Lease|coordination.k8s.io|only|ever generated" "Endpoints"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files naming what clean up never touches: 3"* ]]
  [[ "$output" == *"default.txt line 1: not <kind>|<api group>|<reason>: Event|only ever generated"* ]]
  [[ "$output" == *"default.txt line 2: not <kind>|<api group>|<reason>: Lease|coordination.k8s.io|only|ever generated"* ]]
  [[ "$output" == *"default.txt line 3: not <kind>|<api group>|<reason>: Endpoints"* ]]
}

@test "validate-clean-up-exclusions fails a kind or an API group that is not one" {
  kinds default.txt "Not A Kind||spaces" "|example.org|no kind" "Widget|Example.Org|capitals" "Widget|example org|a space"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: not a kind name or a glob of one: 'Not A Kind'"* ]]
  [[ "$output" == *"line 2: not a kind name or a glob of one: ''"* ]]
  [[ "$output" == *"line 3: not an API group or a glob of one: 'Example.Org'"* ]]
  [[ "$output" == *"line 4: not an API group or a glob of one: 'example org'"* ]]
}

@test "validate-clean-up-exclusions fails a line that would exclude every kind" {
  kinds default.txt "*||everything in the core group" "*|*|everything" "??*|*|everything again" "*|example.org|a whole group, which is fine"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files naming what clean up never touches: 3"* ]]
  [[ "$output" == *"line 1: would exclude every kind: *|"* ]]
  [[ "$output" == *"line 2: would exclude every kind: *|*"* ]]
  [[ "$output" == *"line 3: would exclude every kind: ??*|*"* ]]
}

@test "validate-clean-up-exclusions fails a kinds line with no reason" {
  kinds default.txt "Event||"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: no reason given for Event|"* ]]
}

@test "validate-clean-up-exclusions fails a kind said twice, in one file or across two" {
  kinds default.txt "Event||only ever generated" "Lease|coordination.k8s.io|only ever generated" "Event||again"
  kinds ours.txt "Lease|coordination.k8s.io|ours too"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"excluded-kinds/default.txt line 3: already said at excluded-kinds/default.txt line 1: Event|"* ]]
  [[ "$output" == *"excluded-kinds/ours.txt line 1: already said at excluded-kinds/default.txt line 2: Lease|coordination.k8s.io"* ]]
}

@test "validate-clean-up-exclusions fails each of the kinds clean up decides about itself" {
  kinds default.txt "ConfigMap||ours" "Secret||ours" "Job|batch|ours" "Namespace||ours" "CustomResourceDefinition|apiextensions.k8s.io|ours"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files naming what clean up never touches: 5"* ]]
  [[ "$output" == *"line 1: ConfigMap is decided by clean up itself and cannot be named here"* ]]
  [[ "$output" == *"line 5: CustomResourceDefinition is decided by clean up itself and cannot be named here"* ]]
}

@test "validate-clean-up-exclusions lets through a kind of that name in another API group" {
  kinds default.txt "Job|batch.volcano.sh|a different Job"
  run validate-clean-up-exclusions
  [ "$status" -eq 0 ]
}

# Resources never removed

@test "validate-clean-up-exclusions passes resources named in each of the four ways, of any kind" {
  resources default.txt "# ours" "" \
    "ServiceAccount||name|default|every namespace has one" \
    "Service||name|legacy-*|kept for the old system" \
    "Secret||type|kubernetes.io/service-account-token|a token" \
    "Deployment|apps|label|app.kubernetes.io/managed-by=envoy-gateway|made by envoy gateway" \
    "Pod||label|keep|somebody asked" \
    "ConfigMap||annotation|example.org/keep|somebody asked"
  run validate-clean-up-exclusions
  [ "$status" -eq 0 ]
}

@test "validate-clean-up-exclusions fails a resources line that does not have exactly five fields" {
  resources default.txt "ServiceAccount||default|every namespace has one" "ServiceAccount||name|default|every|namespace"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"Problems in the files naming what clean up never touches: 2"* ]]
  [[ "$output" == *"line 1: not <kind>|<api group>|<how>|<value>|<reason>: ServiceAccount||default|every namespace has one"* ]]
  [[ "$output" == *"line 2: not <kind>|<api group>|<how>|<value>|<reason>: ServiceAccount||name|default|every|namespace"* ]]
}

@test "validate-clean-up-exclusions fails a resources line whose kind or API group is a glob or not one at all" {
  resources default.txt "*||name|default|any kind" "Widget|*.example.org|name|one|any group" "Not A Kind||name|one|spaces"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: not a kind name: '*'"* ]]
  [[ "$output" == *"line 2: not an API group: '*.example.org'"* ]]
  [[ "$output" == *"line 3: not a kind name: 'Not A Kind'"* ]]
}

@test "validate-clean-up-exclusions fails a way to match it does not know" {
  resources default.txt "ServiceAccount||called|default|every namespace has one"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: not name, type, label or annotation: 'called'"* ]]
}

@test "validate-clean-up-exclusions fails a value that does not fit the way it matches" {
  resources default.txt "Service||name|has a space|one" "Service||name||two" "Pod||label|a=b=c|three" "Pod||annotation|key=value|four" "Secret||type|has a space|five"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: not a name or a glob of one: 'has a space'"* ]]
  [[ "$output" == *"line 2: not a name or a glob of one: ''"* ]]
  [[ "$output" == *"line 3: not a label key or key=value: 'a=b=c'"* ]]
  [[ "$output" == *"line 4: not an annotation key: 'key=value'"* ]]
  [[ "$output" == *"line 5: not a Secret type: 'has a space'"* ]]
}

@test "validate-clean-up-exclusions fails a type on anything but a Secret" {
  resources default.txt "ConfigMap||type|Opaque|not a Secret" "Secret|example.org|type|Opaque|not that Secret"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"line 1: only a Secret has a type to go by, not ConfigMap"* ]]
  [[ "$output" == *"line 2: only a Secret has a type to go by, not Secret"* ]]
}

@test "validate-clean-up-exclusions fails a resources line with no reason, or said twice" {
  resources default.txt "ServiceAccount||name|default|" "Service||name|legacy-*|kept"
  resources ours.txt "Service||name|legacy-*|kept again"
  run validate-clean-up-exclusions
  [ "$status" -eq 53 ]
  [[ "$output" == *"default.txt line 1: no reason given for ServiceAccount name default"* ]]
  [[ "$output" == *"excluded-resources/ours.txt line 1: already said at excluded-resources/default.txt line 2: Service||name|legacy-*"* ]]
}
