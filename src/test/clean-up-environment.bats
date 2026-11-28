#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for clean-up-environment: the one clean up script a deploy calls, which
# runs each clean up step in order and stops at one that fails.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl" "${TEST_RUN_BASE}/work/manifests/api"
  export ENVIRONMENT="run-omg"
  export ENVIRONMENT_TYPE="env"
  CLEANUP="${TEST_RUN_BASE}/work/cleanup"
  printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: api\n' > "${TEST_RUN_BASE}/work/manifests/api/deployment.yaml"
}

teardown() {
  teardown_test_dirs
}

@test "clean-up-environment lays out what the steps go by" {
  run clean-up-environment
  [ "$status" -eq 0 ]
  for file in all-api-kinds excluded-kinds eligible-namespaced eligible-cluster-scoped declared declared-namespaced declared-cluster-scoped; do
    [ -f "${CLEANUP}/${file}" ]
  done
  [ "$(<"${CLEANUP}/declared")" = "Deployment|apps|api|api/deployment.yaml" ]
}

@test "clean-up-environment removes nothing yet" {
  run clean-up-environment
  [ "$status" -eq 0 ]
  run grep -v -- "^api-resources " "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "clean-up-environment stops, with its exit code, at a step that fails" {
  cat > "${TEST_MOCK_BIN}/clean-up-preparation" << 'MOCK'
#!/usr/bin/env bash
exit 50
MOCK
  chmod +x "${TEST_MOCK_BIN}/clean-up-preparation"
  run clean-up-environment
  [ "$status" -eq 50 ]
}
