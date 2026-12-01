#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for deploy-version-finished: whether this version has already finished
# deploying, read from the deploy state ConfigMap and answered with a file.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl"
  export ENVIRONMENT="run-omg"
  export ENVIRONMENT_TYPE="env"
  export VERSION="1.2.3"
  ANSWER="${TEST_RUN_BASE}/work/deploy-state/already-finished"
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  LOG="${TEST_RUN_BASE}/work/container.log"
}

teardown() {
  teardown_test_dirs
}

@test "deploy-version-finished says yes, and when, for this version finished and stable" {
  deploy_state_holds run-omg stable 1.2.3 2026-11-29T10:16:20Z
  run deploy-version-finished
  [ "$status" -eq 0 ]
  [ "$(<"${ANSWER}")" = "2026-11-29T10:16:20Z" ]
  grep -qF "Version 1.2.3 already finished deploying at 2026-11-29T10:16:20Z" "${LOG}"
}

@test "deploy-version-finished says no when no deploy state has been recorded yet" {
  run deploy-version-finished
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
  grep -qF "No deploy state recorded yet in ConfigMap run-omg-deploy-state, so version 1.2.3 has not finished deploying" "${LOG}"
}

@test "deploy-version-finished says no when the last version to finish is another one" {
  deploy_state_holds run-omg stable 1.2.2
  run deploy-version-finished
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
  grep -qF "Version 1.2.3 has not finished deploying: the state recorded is 'stable' and the last version to finish is '1.2.2'" "${LOG}"
}

@test "deploy-version-finished says no for this version when a later run of it did not end stable, so it can try again" {
  local state
  for state in failed deploying interrupted; do
    deploy_state_holds run-omg "${state}" 1.2.3
    run deploy-version-finished
    [ "$status" -eq 0 ]
    [ ! -e "${ANSWER}" ]
    grep -qF "the state recorded is '${state}' and the last version to finish is '1.2.3'" "${LOG}"
  done
}

@test "deploy-version-finished says no, and that it is deploying as normal, when the deploy state cannot be read" {
  deploy_state_holds run-omg stable 1.2.3
  cluster_fails get
  run deploy-version-finished
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
  grep -qF "Could not read the deploy state in ConfigMap run-omg-deploy-state, so deploying as normal" "${LOG}"
  [ ! -e "${TEST_RUN_BASE}/work/notifications.log" ]
}

@test "deploy-version-finished takes away an earlier yes when the answer is now no" {
  mkdir -p "$(dirname "${ANSWER}")"
  echo "2026-11-28T08:00:00Z" > "${ANSWER}"
  run deploy-version-finished
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
}

@test "deploy-version-finished only reads, and asks the cluster once" {
  deploy_state_holds run-omg stable 1.2.3
  run deploy-version-finished
  [ "$status" -eq 0 ]
  [ "$(<"${K_LOG}")" = "get configmap run-omg-deploy-state -o yaml" ]
}
