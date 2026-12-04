#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the k (namespace-locked kubectl wrapper) script, which is for a
# person at a prompt. The scripts use k2: see k2.bats.
# k hardcodes /kd/work/audit/kubectl/manual for its audit files.
# k uses ENVIRONMENT which is set by the environment build process.

load test_helper

setup() {
  setup_test_dirs
  install_mock_kubectl
  # k writes to /kd/work/audit/kubectl/manual (hardcoded), which init makes
  mkdir -p /kd/work/audit/kubectl/manual
  export ENVIRONMENT="test-namespace"
}

teardown() {
  rm -rf /kd/work/audit/kubectl/*
  teardown_test_dirs
}

@test "k passes arguments through to kubectl with namespace" {
  run k get pods
  [ "$status" -eq 0 ]
  [[ "$output" == *"test-namespace"* ]]
  [[ "$output" == *"get"* ]]
  [[ "$output" == *"pods"* ]]
}

@test "k creates audit log entry" {
  k get deployments
  local count
  count=$(ls /kd/work/audit/kubectl/manual/ | wc -l)
  [ "${count}" -ge 1 ]
}

@test "k logs the full command in audit file" {
  k apply -f /tmp/test.yaml
  local audit_file
  audit_file=$(ls -t /kd/work/audit/kubectl/manual/ | head -1)
  local content
  content=$(</kd/work/audit/kubectl/manual/"${audit_file}")
  [[ "${content}" == *"kubectl -n test-namespace apply -f /tmp/test.yaml"* ]]
}

@test "k forwards multiple arguments correctly" {
  run k get pods -o wide --show-labels
  [ "$status" -eq 0 ]
  [[ "$output" == *"get pods -o wide --show-labels"* ]]
}

@test "k keeps every call in a file of its own, named manual- and when it was made to the microsecond" {
  # Whatever another test left in there is not counted
  local before
  before=$(ls /kd/work/audit/kubectl/manual/ | wc -l)
  k get pods
  k get deployments
  k get services
  [ "$(ls /kd/work/audit/kubectl/manual/ | wc -l)" -eq "$(( before + 3 ))" ]
  # The three newest, which by name is the order they were made in
  local name
  local said=""
  while IFS= read -r name; do
    [[ "${name}" =~ ^manual-[0-9]+[.,][0-9]{6}$ ]]
    said+="$(<"/kd/work/audit/kubectl/manual/${name}")"$'\n'
  done < <(ls /kd/work/audit/kubectl/manual/ | LC_ALL=C sort | tail -n 3)
  [ "${said}" = "kubectl -n test-namespace get pods
kubectl -n test-namespace get deployments
kubectl -n test-namespace get services
" ]
}

@test "k passes on the exit code of kubectl" {
  cat > "${TEST_MOCK_BIN}/kubectl" << 'MOCK'
#!/usr/bin/env bash
exit 17
MOCK
  chmod +x "${TEST_MOCK_BIN}/kubectl"
  run k get pods
  [ "$status" -eq 17 ]
}

@test "k fails, and runs no kubectl, when its audit dir is not there: init has to have run" {
  rmdir /kd/work/audit/kubectl/manual
  run k get pods
  [ "$status" -ne 0 ]
  [ ! -e "${TEST_RUN_BASE}/work/kubectl-commands.log" ]
}
