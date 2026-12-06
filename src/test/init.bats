#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for init: the set up every entry point does before anything else.

load test_helper

setup() {
  setup_test_dirs
  install_mock_notify
  WORK="${TEST_RUN_BASE}/work"
}

teardown() {
  teardown_test_dirs
}

@test "init makes the dirs the steps of every entry point assume are there" {
  run init
  [ "$status" -eq 0 ]
  [ -d "${WORK}/manifests" ]
  [ -d "${WORK}/decrypted" ]
  [ -d "${WORK}/audit" ]
  [ -d "${WORK}/audit/kubectl" ]
  [ -d "${WORK}/audit/kubectl/manual" ]
}

@test "init can be run again, and leaves what is already there as it was" {
  init
  echo "kind: ConfigMap" > "${WORK}/manifests/configmap.yaml"
  echo "a value" > "${WORK}/decrypted/DbPassword"
  echo "kubectl -n run-omg get pods" > "${WORK}/audit/kubectl/2026-12-04_10-00-00_deploy"

  run init
  [ "$status" -eq 0 ]
  [ "$(<"${WORK}/manifests/configmap.yaml")" = "kind: ConfigMap" ]
  [ "$(<"${WORK}/decrypted/DbPassword")" = "a value" ]
  [ "$(<"${WORK}/audit/kubectl/2026-12-04_10-00-00_deploy")" = "kubectl -n run-omg get pods" ]
}

@test "init says what it is doing in the log, and nothing in chat" {
  run init
  [ "$status" -eq 0 ]
  grep -qxF "LOG: Initialising structure..." "${WORK}/container.log"
  [ ! -e "${WORK}/notifications.log" ]
}

@test "init asks nothing of the environment it is in" {
  unset ENVIRONMENT ENVIRONMENT_TYPE VERSION DEPLOY_MODE
  run init
  [ "$status" -eq 0 ]
}
