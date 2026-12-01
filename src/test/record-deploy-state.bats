#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for record-deploy-state: what a deploy is doing, and how the last one
# ended, written to one ConfigMap in the environment's own namespace.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl"
  export ENVIRONMENT="run-omg"
  export ENVIRONMENT_TYPE="env"
  export VERSION="1.2.3"
  CLUSTER="${TEST_RUN_BASE}/work/mock-k-cluster"
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  PATCH="patch configmap run-omg-deploy-state --type merge -p"
  WHEN='"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"'
}

teardown() {
  teardown_test_dirs
}

# The ConfigMap is already in the cluster, from an earlier write
already_there() {
  mkdir -p "${CLUSTER}/configmaps"
  touch "${CLUSTER}/configmaps/run-omg-deploy-state"
}

# The one patch a call made, when the ConfigMap was there
the_patch() {
  [ "$(wc -l < "${K_LOG}")" -eq 1 ]
  cat "${K_LOG}"
}

@test "record-deploy-state started says which version is deploying, in which phase and since when, and clears the lock and the last failure" {
  already_there
  run record-deploy-state started "Pre-validation"
  [ "$status" -eq 0 ]
  [[ "$(the_patch)" =~ ^${PATCH}\ \{\"data\":\{\"version\":\"1\.2\.3\",\"state\":\"deploying\",\"phase\":\"Pre-validation\",\"lock\":null,\"started\":${WHEN},\"updated\":${WHEN},\"failed-phase\":null,\"exit-code\":null\}\}$ ]]
}

@test "record-deploy-state makes the ConfigMap when it is not there, by server-side apply as this environment, then writes to it" {
  run record-deploy-state started "Pre-validation"
  [ "$status" -eq 0 ]
  local manifest="${TEST_RUN_BASE}/work/deploy-state/configmap-deploy-state.yaml"
  [ "$(wc -l < "${K_LOG}")" -eq 3 ]
  [[ "$(sed -n 1p "${K_LOG}")" == "patch configmap run-omg-deploy-state "* ]]
  [ "$(sed -n 2p "${K_LOG}")" = "apply --server-side --field-manager=kaptain/env/run-omg -R -f ${manifest}" ]
  [ "$(sed -n 1p "${K_LOG}")" = "$(sed -n 3p "${K_LOG}")" ]
}

@test "record-deploy-state makes the ConfigMap empty but for the label that says whose it is" {
  run record-deploy-state started "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(<"${TEST_RUN_BASE}/work/deploy-state/configmap-deploy-state.yaml")" = "apiVersion: v1
kind: ConfigMap
metadata:
  name: run-omg-deploy-state
  labels:
    kaptain.org/environment: run-omg" ]
}

@test "record-deploy-state makes the ConfigMap once: when it is there it only writes" {
  record-deploy-state started "Pre-validation"
  record-deploy-state phase "Preparing manifests"
  [ "$(grep -c -- "^apply " "${K_LOG}")" -eq 1 ]
  [ "$(tail -n 1 "${K_LOG}" | cut -d' ' -f1-3)" = "patch configmap run-omg-deploy-state" ]
}

@test "record-deploy-state phase in a lock says the phase, the lock and when, in one write" {
  already_there
  run record-deploy-state phase "Main deploy" "Deploy"
  [ "$status" -eq 0 ]
  [[ "$(the_patch)" =~ ^${PATCH}\ \{\"data\":\{\"phase\":\"Main\ deploy\",\"lock\":\"Deploy\",\"updated\":${WHEN}\}\}$ ]]
}

@test "record-deploy-state phase outside a lock takes the lock away, whether it is given none or an empty one" {
  already_there
  run record-deploy-state phase "Checking stability"
  [ "$status" -eq 0 ]
  [[ "$(the_patch)" =~ ^${PATCH}\ \{\"data\":\{\"phase\":\"Checking\ stability\",\"lock\":null,\"updated\":${WHEN}\}\}$ ]]
  rm "${K_LOG}"
  run record-deploy-state phase "Checking stability" ""
  [ "$status" -eq 0 ]
  [[ "$(the_patch)" =~ ^${PATCH}\ \{\"data\":\{\"phase\":\"Checking\ stability\",\"lock\":null,\"updated\":${WHEN}\}\}$ ]]
}

@test "record-deploy-state failed says the version, the phase that failed and what it exited with, and that no lock is held" {
  already_there
  run record-deploy-state failed "Main deploy" 56
  [ "$status" -eq 0 ]
  [[ "$(the_patch)" =~ ^${PATCH}\ \{\"data\":\{\"version\":\"1\.2\.3\",\"state\":\"failed\",\"lock\":null,\"failed-phase\":\"Main\ deploy\",\"exit-code\":\"56\",\"updated\":${WHEN}\}\}$ ]]
}

@test "record-deploy-state interrupted says only that, and that no lock is held" {
  already_there
  run record-deploy-state interrupted
  [ "$status" -eq 0 ]
  [[ "$(the_patch)" =~ ^${PATCH}\ \{\"data\":\{\"state\":\"interrupted\",\"lock\":null,\"updated\":${WHEN}\}\}$ ]]
}

@test "record-deploy-state finished is the whole end in one write: stable, the last phase, and which version finished and when" {
  already_there
  run record-deploy-state finished "Complete"
  [ "$status" -eq 0 ]
  [[ "$(the_patch)" =~ ^${PATCH}\ \{\"data\":\{\"state\":\"stable\",\"phase\":\"Complete\",\"lock\":null,\"finished-version\":\"1\.2\.3\",\"finished-at\":${WHEN},\"updated\":${WHEN}\}\}$ ]]
}

@test "record-deploy-state never names the last finished run except when a run finishes" {
  already_there
  record-deploy-state started "Pre-validation"
  record-deploy-state phase "Main deploy" "Deploy"
  record-deploy-state failed "Main deploy" 56
  record-deploy-state interrupted
  run grep -F "finished-" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "record-deploy-state writes a value with quotes or backslashes in it as valid JSON" {
  already_there
  run record-deploy-state phase 'Applying "the" lot\now' 'Lock "one"'
  [ "$status" -eq 0 ]
  grep -qF '"phase":"Applying \"the\" lot\\now","lock":"Lock \"one\""' "${K_LOG}"
}

@test "record-deploy-state does not fail when the write is refused, and says so in the log" {
  already_there
  touch "${CLUSTER}/patch-fails"
  run record-deploy-state phase "Main deploy" "Deploy"
  [ "$status" -eq 0 ]
  grep -qF "Could not record the deploy state (phase) in ConfigMap run-omg-deploy-state, carrying on" "${TEST_RUN_BASE}/work/container.log"
  [ ! -e "${TEST_RUN_BASE}/work/notifications.log" ]
}

@test "record-deploy-state does not fail when the ConfigMap cannot be made" {
  cluster_fails apply
  run record-deploy-state started "Pre-validation"
  [ "$status" -eq 0 ]
  grep -qF "Could not record the deploy state (started)" "${TEST_RUN_BASE}/work/container.log"
}

@test "record-deploy-state fails only on being called wrongly" {
  run record-deploy-state
  [ "$status" -eq 42 ]
  run record-deploy-state celebrated
  [ "$status" -eq 42 ]
  run record-deploy-state started
  [ "$status" -eq 42 ]
  run record-deploy-state phase
  [ "$status" -eq 42 ]
  run record-deploy-state phase "Main deploy" "Deploy" extra
  [ "$status" -eq 42 ]
  run record-deploy-state failed "Main deploy"
  [ "$status" -eq 42 ]
  run record-deploy-state interrupted early
  [ "$status" -eq 42 ]
  run record-deploy-state finished
  [ "$status" -eq 42 ]
  [ ! -e "${K_LOG}" ]
}
