#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the apply and apply-force entry points, which are for use by hand
# and go through k, and for apply2 and apply-force2, which are for the scripts:
# those take the caller's name first and go through k2.
#
# All four take one file or one directory, and hand on whatever kubectl
# arguments follow the path.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  copy_fixture_manifests
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl"
  export ENVIRONMENT="test-env"
  export ENVIRONMENT_TYPE="env"
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  MANIFEST="${TEST_RUN_BASE}/manifests/configmap.yaml"
}

teardown() {
  teardown_test_dirs
}

@test "apply applies a file under the environment field manager" {
  run apply "${MANIFEST}"
  [ "$status" -eq 0 ]
  grep -q "apply --server-side --field-manager=kaptain/env/test-env -R -f ${MANIFEST}" "${K_LOG}"
}

@test "apply applies a directory" {
  run apply "${TEST_RUN_BASE}/manifests"
  [ "$status" -eq 0 ]
  grep -q "apply --server-side --field-manager=kaptain/env/test-env -R -f ${TEST_RUN_BASE}/manifests" "${K_LOG}"
}

@test "apply hands anything after the path on to kubectl as it is" {
  run apply "${MANIFEST}" -o json
  [ "$status" -eq 0 ]
  grep -qx "apply --server-side --field-manager=kaptain/env/test-env -R -f ${MANIFEST} -o json" "${K_LOG}"
}

@test "apply with only a path hands kubectl nothing more" {
  run apply "${MANIFEST}"
  [ "$status" -eq 0 ]
  grep -qx "apply --server-side --field-manager=kaptain/env/test-env -R -f ${MANIFEST}" "${K_LOG}"
}

@test "apply never forces conflicts" {
  run apply "${MANIFEST}"
  [ "$status" -eq 0 ]
  ! grep -q -- "--force-conflicts" "${K_LOG}"
}

@test "apply-force forces conflicts" {
  run apply-force "${MANIFEST}"
  [ "$status" -eq 0 ]
  grep -q "apply --server-side --field-manager=kaptain/env/test-env --force-conflicts -R -f ${MANIFEST}" "${K_LOG}"
}

@test "apply-force applies a directory" {
  run apply-force "${TEST_RUN_BASE}/manifests"
  [ "$status" -eq 0 ]
  grep -q -- "--force-conflicts -R -f ${TEST_RUN_BASE}/manifests" "${K_LOG}"
}

@test "apply passes through the exit code from k" {
  cat > "${TEST_MOCK_BIN}/k" << 'MOCK'
#!/usr/bin/env bash
exit 17
MOCK
  chmod +x "${TEST_MOCK_BIN}/k"
  run apply "${MANIFEST}"
  [ "$status" -eq 17 ]
}

@test "apply fails without a path" {
  run apply
  [ "$status" -ne 0 ]
  [ ! -f "${K_LOG}" ]
}

@test "apply-force hands anything after the path on to kubectl as it is" {
  run apply-force "${MANIFEST}" --dry-run=server
  [ "$status" -eq 0 ]
  grep -qx "apply --server-side --field-manager=kaptain/env/test-env --force-conflicts -R -f ${MANIFEST} --dry-run=server" "${K_LOG}"
}

@test "apply and apply-force go through k, not k2, and need no caller" {
  # A k2 that would say so if it were called
  cat > "${TEST_MOCK_BIN}/k2" << 'MOCK'
#!/usr/bin/env bash
echo "k2 was called" >&2
exit 99
MOCK
  run apply "${MANIFEST}"
  [ "$status" -eq 0 ]
  run apply-force "${MANIFEST}"
  [ "$status" -eq 0 ]
}

# apply2 and apply-force2: for the scripts

@test "apply2 applies a file under the environment field manager, for the caller it is given" {
  run apply2 reapply-self-if-changed "${MANIFEST}"
  [ "$status" -eq 0 ]
  grep -qx "apply --server-side --field-manager=kaptain/env/test-env -R -f ${MANIFEST}" "${K_LOG}"
}

@test "apply2 hands anything after the path on to kubectl as it is" {
  run apply2 reapply-self-if-changed "${MANIFEST}" -o json
  [ "$status" -eq 0 ]
  grep -qx "apply --server-side --field-manager=kaptain/env/test-env -R -f ${MANIFEST} -o json" "${K_LOG}"
}

@test "apply2 never forces conflicts" {
  run apply2 reapply-self-if-changed "${MANIFEST}"
  [ "$status" -eq 0 ]
  ! grep -q -- "--force-conflicts" "${K_LOG}"
}

@test "apply-force2 forces conflicts, for the caller it is given, and hands on what follows the path" {
  run apply-force2 reapply-self-if-changed "${MANIFEST}" --dry-run=server
  [ "$status" -eq 0 ]
  grep -qx "apply --server-side --field-manager=kaptain/env/test-env --force-conflicts -R -f ${MANIFEST} --dry-run=server" "${K_LOG}"
}

@test "apply2 and apply-force2 give k2 the caller first, then the command" {
  cat > "${TEST_MOCK_BIN}/k2" << 'MOCK'
#!/usr/bin/env bash
echo "$*" >> "${RUN_BASE_PATH}/work/k2-calls.log"
MOCK
  run apply2 apply-jobs "${MANIFEST}" -o json
  [ "$status" -eq 0 ]
  run apply-force2 apply-jobs "${MANIFEST}"
  [ "$status" -eq 0 ]
  [ "$(<"${TEST_RUN_BASE}/work/k2-calls.log")" = "apply-jobs apply --server-side --field-manager=kaptain/env/test-env -R -f ${MANIFEST} -o json
apply-jobs apply --server-side --field-manager=kaptain/env/test-env --force-conflicts -R -f ${MANIFEST}" ]
}

@test "apply2 fails a call whose first argument is a path, not a caller: a script that forgot to say who it is" {
  run apply2 "${MANIFEST}"
  [ "$status" -ne 0 ]
  [ ! -f "${K_LOG}" ]
}

@test "apply2 passes through the exit code from k2" {
  cat > "${TEST_MOCK_BIN}/k2" << 'MOCK'
#!/usr/bin/env bash
exit 17
MOCK
  run apply2 apply-jobs "${MANIFEST}"
  [ "$status" -eq 17 ]
}
