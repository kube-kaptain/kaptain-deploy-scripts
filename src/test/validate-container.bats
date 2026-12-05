#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the validate-container script.
# validate-container checks mount paths, and the few env vars a manifest must
# not change (the rest are in validate-environment).

load test_helper

setup() {
  setup_test_dirs
  install_mock_notify
  # Cleanup config ships as a build-owned ConfigMap in the image: the policy
  # document plus the schema it was validated against, unpacked to files here.
  write_cleanup_policy_configmap
  install_mock_jv 0
}

teardown() {
  teardown_test_dirs
}

# Stand-in for the schema validator, recording the arguments it was called with
# so the call shape can be asserted. The real one is covered by validate-tooling.
install_mock_jv() {
  local exit_code="${1:-0}"
  cat > "${TEST_MOCK_BIN}/jv" << MOCK
#!/usr/bin/env bash
echo "\$@" >> "\${RUN_BASE_PATH}/work/jv-calls.log"
exit ${exit_code}
MOCK
  chmod +x "${TEST_MOCK_BIN}/jv"
}

@test "validate-container passes with all requirements met" {
  # Create required passphrase file
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  run validate-container
  [ "$status" -eq 0 ]
  [[ "$output" == *"validation passed"* ]]
}

@test "validate-container fails when secret mount missing" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  rm -rf "${TEST_MOUNT_BASE}/secret"
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"Secret mount not found"* ]]
}

@test "validate-container fails when configmap mount missing" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  rmdir "${TEST_MOUNT_BASE}/configmap"
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"ConfigMap mount not found"* ]]
}

@test "validate-container fails when environmentPassphrase missing" {
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"environmentPassphrase not found"* ]]
}

@test "validate-container fails when NOTIFY_ECHO_ONLY is set" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  export NOTIFY_ECHO_ONLY=true
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"NOTIFY_ECHO_ONLY is set at runtime"* ]]
}

@test "validate-container fails when NOTIFY_ECHO_ONLY is set to anything at all" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  export NOTIFY_ECHO_ONLY=false
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"NOTIFY_ECHO_ONLY is set at runtime"* ]]
}

@test "validate-container counts multiple failures" {
  rm -rf "${TEST_MOUNT_BASE}/secret"
  rmdir "${TEST_MOUNT_BASE}/configmap"
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"errors"* ]]
}

# =============================================================================
# TZ and LC_ALL - the image sets them and validate-environment checks that it
# has. A manifest's env section can still change them, which is refused here.
# =============================================================================

@test "validate-container fails when TZ is not UTC" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  export TZ="Pacific/Auckland"
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"TZ must be 'UTC', got 'Pacific/Auckland' - remove it from the env section of the manifest that runs this pod"* ]]
}

@test "validate-container fails when TZ is set to nothing" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  export TZ=""
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"TZ must be 'UTC', got '' - remove it from the env section of the manifest that runs this pod"* ]]
}

@test "validate-container fails when LC_ALL is not C.UTF-8" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  export LC_ALL="C"
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"LC_ALL must be 'C.UTF-8', got 'C' - remove it from the env section of the manifest that runs this pod"* ]]
}

# =============================================================================
# Variables that change how bash runs every script - the rule in
# lib/refused-variables.bash, which validate-environment applies when the build
# runs it and this applies in a deploy. Each one is covered by itself there.
# Given with env, never exported here: exported, they would change how bats
# itself runs.
# =============================================================================

@test "validate-container refuses each variable that changes how bash runs every script" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  : > "${TEST_RUN_BASE}/bash-env"
  run env BASH_ENV="${TEST_RUN_BASE}/bash-env" POSIXLY_CORRECT= SHELLOPTS=hashall BASHOPTS=cmdhist validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"BASH_ENV is set to '${TEST_RUN_BASE}/bash-env' - "* ]]
  [[ "$output" == *"POSIXLY_CORRECT is set - "* ]]
  [[ "$output" == *"SHELLOPTS is in the environment - "* ]]
  [[ "$output" == *"BASHOPTS is in the environment - "* ]]
  [[ "$output" == *"failed with 4 errors"* ]]
}

# =============================================================================
# Cleanup policy - extracted to work files, then validated against its schema
#
# The extraction is what later deploy scripts read; the validation is a second
# opinion on what the build already checked before packaging.
# =============================================================================

@test "validate-container extracts both cleanup policy keys to work files" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  run validate-container
  [ "$status" -eq 0 ]
  [[ "$(cat "${RUN_BASE_PATH}/work/cleanup/cleanup-policy.yaml")" == *"kind: kubernetes-run-environment"* ]]
  [[ "$(cat "${RUN_BASE_PATH}/work/cleanup/kaptainpm-schema.json")" == *"json-schema.org"* ]]
}

@test "validate-container validates the extracted document against the extracted schema" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  run validate-container
  [ "$status" -eq 0 ]
  [[ "$(cat "${RUN_BASE_PATH}/work/jv-calls.log")" == "${RUN_BASE_PATH}/work/cleanup/kaptainpm-schema.json ${RUN_BASE_PATH}/work/cleanup/cleanup-policy.yaml" ]]
}

@test "validate-container fails when the cleanup policy does not validate" {
  echo "test-passphrase" > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
  install_mock_jv 1
  run validate-container
  [ "$status" -eq 44 ]
  [[ "$output" == *"does not validate against the schema"* ]]
}
