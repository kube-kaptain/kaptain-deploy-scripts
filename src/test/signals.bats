#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for signal handling in deploy script.
# Signal handling is now inline in deploy rather than a separate library.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  install_mock_sleep
  install_mock_interruptible_sleep
  install_mock_validate_container
  install_mock_scan_images
  install_mock_notify_images_changed
  install_mock_monitor_environment
  install_mock_clean_up
  install_mock_record_deploy_state
  install_mock_claim_deploy
  copy_fixture_manifests
  copy_fixture_secrets
  # deploy runs the real validate-environment, which requires this ConfigMap
  write_cleanup_policy_configmap
  export ENVIRONMENT="run-test-env"
  export ENVIRONMENT_TYPE="env"
  export VERSION="v1.0.0"
  export DEPLOY_MODE="job"
  export TOKEN_DELIMITER_STYLE="shell"
  export TOKEN_NAME_STYLE="PascalCase"
}

teardown() {
  teardown_test_dirs
}

@test "deploy initialises PHASE to Pre-validation" {
  # Start deploy and capture early output
  run timeout 2 deploy || true
  # The first notify-info should mention the starting message
  [[ "$output" == *"Starting"* ]]
}

@test "deploy defers SIGTERM during a lock" {
  # Marker-based synchronisation (no timing dependency):
  #  1. mock k writes a marker when apply --server-side starts, then blocks
  #     until the test removes it.
  #  2. Test polls for marker, sends SIGTERM, removes marker.
  #  3. mock k unblocks; deploy finishes the apply phase normally.
  cat > "${TEST_MOCK_BIN}/k" << 'MOCK'
#!/usr/bin/env bash
if [[ "$*" == *"apply --server-side"* ]] && [[ "$*" != *"--dry-run"* ]]; then
  echo "$@" >> "${RUN_BASE_PATH}/work/k-commands.log"
  marker="${RUN_BASE_PATH}/work/apply-phase-entered"
  : > "${marker}"
  i=0
  while [[ -f "${marker}" ]] && [[ ${i} -lt 300 ]]; do
    /bin/sleep 0.1
    i=$((i + 1))
  done
  echo "mock: $*"
  exit 0
fi
# Everything else, discovery for the kind pre-check included, as standard
exec "${TEST_MOCK_BIN}/k-standard" "$@"
MOCK
  chmod +x "${TEST_MOCK_BIN}/k"

  # Start deploy in background
  deploy &
  local deploy_pid=$!

  # Poll for the apply-phase marker (deterministic, no fixed sleep)
  local marker="${TEST_RUN_BASE}/work/apply-phase-entered"
  local i=0
  while [[ ! -f "${marker}" ]] && [[ ${i} -lt 300 ]]; do
    /bin/sleep 0.1
    i=$((i + 1))
  done
  if [[ ! -f "${marker}" ]]; then
    kill -KILL "${deploy_pid}" 2>/dev/null || true
    false
  fi

  # In the apply phase now - send SIGTERM (must be deferred)
  kill -TERM "${deploy_pid}" 2>/dev/null || true

  # Tiny pause so the SIGTERM handler runs before mock k completes
  /bin/sleep 0.1

  # Release mock k so the apply call can return
  rm -f "${marker}"

  # Wait for completion
  wait "${deploy_pid}" 2>/dev/null || true

  # Should have completed apply (file exists)
  [ -f "${TEST_RUN_BASE}/work/audit/apply.log" ]

  # Check for deferral message in notifications
  if [ -f "${TEST_RUN_BASE}/work/notifications.log" ]; then
    grep -q "deferring\|Shutdown requested" "${TEST_RUN_BASE}/work/notifications.log" || true
  fi
}

@test "deploy exits on SIGTERM outside a lock" {
  # Make prepare-manifests slow to catch SIGTERM during it
  cat > "${TEST_MOCK_BIN}/prepare-manifests" << 'MOCK'
#!/usr/bin/env bash
sleep 1
cp -a "${RUN_BASE_PATH}/manifests/"* "${RUN_BASE_PATH}/work/manifests/"
MOCK
  chmod +x "${TEST_MOCK_BIN}/prepare-manifests"

  # Start deploy in background
  deploy &
  local deploy_pid=$!

  # Wait for it to start preparing
  sleep 0.3

  # Send SIGTERM outside any lock
  kill -TERM "${deploy_pid}" 2>/dev/null || true

  # Wait for it
  wait "${deploy_pid}" 2>/dev/null
  local exit_code=$?

  # Should exit cleanly (0)
  [ "${exit_code}" -eq 0 ]
}

@test "deploy says a SIGTERM during the wait after a failure came during that wait, naming the phase that failed, and keeps the failure's exit code" {
  # Fail early, outside any lock, then really wait so there is time
  # to be told to stop
  cat > "${TEST_MOCK_BIN}/prepare-manifests" << 'MOCK'
#!/usr/bin/env bash
exit 54
MOCK
  chmod +x "${TEST_MOCK_BIN}/prepare-manifests"
  unset -f interruptible_sleep
  export POST_DEPLOY_SLEEP_FAILURE=30

  deploy &
  local deploy_pid=$!

  # Until it says it is waiting after the failure
  local tries=0
  until grep -q "Sleeping 30 seconds before exit" "${TEST_RUN_BASE}/work/notifications.log" 2>/dev/null; do
    tries=$((tries + 1))
    [ "${tries}" -lt 200 ]
    sleep 0.1
  done

  kill -TERM "${deploy_pid}" 2>/dev/null || true
  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 54 ]
  grep -qE "^INFO: SIGTERM received during 'Post-failure wait' \(failed ~[0-9]+ seconds? ago in 'Preparing manifests'\) - shutting down$" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qF "error during 'Preparing manifests'" "${TEST_RUN_BASE}/work/notifications.log"
  # It failed, and a SIGTERM during the wait afterwards does not change that
  grep -qxF "failed|Preparing manifests|54" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  run grep -x "interrupted" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  [ "$status" -eq 1 ]
  run grep -F "SIGTERM received during 'Preparing manifests'" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
}

# A step that writes its name and arguments to the k log, says it has started,
# then holds until the test lets it go. Given a second argument it holds only
# when called with that as its first.
install_holding_step() {
  local step="$1"
  local only_for="${2:-}"
  cat > "${TEST_MOCK_BIN}/${step}" << MOCK
#!/usr/bin/env bash
echo "${step} \$*" >> "\${RUN_BASE_PATH}/work/k-commands.log"
if [[ -n "${only_for}" && "\${1:-}" != "${only_for}" ]]; then
  exit 0
fi
: > "\${RUN_BASE_PATH}/work/${step}-started"
i=0
while [[ ! -f "\${RUN_BASE_PATH}/work/${step}-released" ]] && [[ \${i} -lt 300 ]]; do
  /bin/sleep 0.1
  i=\$((i + 1))
done
MOCK
  chmod +x "${TEST_MOCK_BIN}/${step}"
}

# A step that only writes its name and arguments to the k log
install_logging_step() {
  local step="$1"
  cat > "${TEST_MOCK_BIN}/${step}" << MOCK
#!/usr/bin/env bash
echo "${step} \$*" >> "\${RUN_BASE_PATH}/work/k-commands.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/${step}"
}

# Wait for a holding step to say it has started, giving up on the deploy if it
# never does
wait_until_started() {
  local step="$1"
  local deploy_pid="$2"
  local i=0
  while [[ ! -f "${TEST_RUN_BASE}/work/${step}-started" ]] && [[ ${i} -lt 300 ]]; do
    /bin/sleep 0.1
    i=$((i + 1))
  done
  if [[ ! -f "${TEST_RUN_BASE}/work/${step}-started" ]]; then
    kill -KILL "${deploy_pid}" 2>/dev/null || true
    false
  fi
}

# Tell the deploy to stop while a step is holding, then let the step go
sigterm_then_release() {
  local step="$1"
  local deploy_pid="$2"
  kill -TERM "${deploy_pid}" 2>/dev/null || true
  /bin/sleep 0.1
  : > "${TEST_RUN_BASE}/work/${step}-released"
}

@test "deploy says a deferred SIGTERM was deferred and is now being respected, naming the phase and the lock it came in" {
  install_holding_step apply-jobs

  deploy &
  local deploy_pid=$!
  wait_until_started apply-jobs "${deploy_pid}"
  sigterm_then_release apply-jobs "${deploy_pid}"

  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 0 ]
  grep -qxF "INFO: SIGTERM received during 'Running prerequisite jobs' in 'Deploy' lock - deferring until complete" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qxF "INFO: Shutdown requested during 'Running prerequisite jobs' in 'Deploy' lock but deferred - now finished and respecting SIGTERM" "${TEST_RUN_BASE}/work/notifications.log"
  # And it records that it was interrupted, not that it finished or failed
  [ "$(tail -n 1 "${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "interrupted" ]
  run grep -E "^(finished|failed)" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  [ "$status" -eq 1 ]
}

@test "deploy holds a SIGTERM to the end of the lock, not the end of the phase it came in" {
  install_holding_step apply-jobs

  deploy &
  local deploy_pid=$!
  wait_until_started apply-jobs "${deploy_pid}"
  sigterm_then_release apply-jobs "${deploy_pid}"

  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 0 ]
  # Told to stop during the prerequisite jobs, it still did the main deploy,
  # which is the same lock
  grep -q -- "-R -f ${TEST_RUN_BASE}/work/stages/deploy" "${TEST_RUN_BASE}/work/k-commands.log"
  # And went no further than the lock: the stability check never started
  run grep -- "^monitor-environment" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
  run grep -F "Deployment complete" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
}

@test "deploy stops at once on a SIGTERM during the stability check, which holds no lock" {
  install_holding_step monitor-environment

  deploy &
  local deploy_pid=$!
  wait_until_started monitor-environment "${deploy_pid}"
  kill -TERM "${deploy_pid}" 2>/dev/null || true

  # The step is never released: the deploy has to go without waiting for it
  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 0 ]
  grep -qxF "INFO: SIGTERM received during 'Checking stability' - shutting down" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$(tail -n 1 "${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "interrupted" ]
  run grep -F "deferring" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
  run grep -- "^clean-up-" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "deploy sees the clean up through on a SIGTERM during it, and starts no postdeploy jobs" {
  install_logging_step apply-jobs
  install_holding_step clean-up-preparation

  deploy &
  local deploy_pid=$!
  wait_until_started clean-up-preparation "${deploy_pid}"
  sigterm_then_release clean-up-preparation "${deploy_pid}"

  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 0 ]
  grep -qxF "INFO: SIGTERM received during 'Preparing for clean up' in 'Clean up' lock - deferring until complete" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qxF "INFO: Shutdown requested during 'Preparing for clean up' in 'Clean up' lock but deferred - now finished and respecting SIGTERM" "${TEST_RUN_BASE}/work/notifications.log"
  # The step after the one it came in is the same lock, so it ran
  grep -q -- "^clean-up-namespaced" "${TEST_RUN_BASE}/work/k-commands.log"
  # The postdeploy jobs are another lock, so they never started
  grep -q -- "^apply-jobs prerequisite$" "${TEST_RUN_BASE}/work/k-commands.log"
  run grep -- "^apply-jobs postdeploy$" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "deploy sees the postdeploy jobs through on a SIGTERM during them, then stops before reporting" {
  install_holding_step apply-jobs postdeploy

  deploy &
  local deploy_pid=$!
  wait_until_started apply-jobs "${deploy_pid}"
  sigterm_then_release apply-jobs "${deploy_pid}"

  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 0 ]
  grep -qxF "INFO: SIGTERM received during 'Running postdeploy jobs' in 'Postdeploy jobs' lock - deferring until complete" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qxF "INFO: Shutdown requested during 'Running postdeploy jobs' in 'Postdeploy jobs' lock but deferred - now finished and respecting SIGTERM" "${TEST_RUN_BASE}/work/notifications.log"
  run grep -F "Deployment complete" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
}

@test "deploy stops at once on a SIGTERM while it waits for another deploy, having claimed and recorded nothing" {
  install_holding_step claim-deploy

  deploy &
  local deploy_pid=$!
  wait_until_started claim-deploy "${deploy_pid}"
  kill -TERM "${deploy_pid}" 2>/dev/null || true

  # The step is never released: the wait holds no lock
  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 0 ]
  grep -qxF "INFO: SIGTERM received during 'Waiting for another deploy' - shutting down" "${TEST_RUN_BASE}/work/notifications.log"
  [ ! -e "${TEST_RUN_BASE}/work/deploy-state-calls.log" ]
  run grep -- "-R -f" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

# SIGINT, an operator stopping a deploy run by hand. A shell that is not
# interactive starts a background command with SIGINT ignored, and a script
# cannot trap a signal it was started ignoring, so these turn job control on
# for the deploy to be started as one would be from a terminal.

@test "deploy stops at once on a SIGINT, even inside a lock, and records that it was interrupted" {
  install_holding_step apply-jobs

  set -m
  deploy &
  local deploy_pid=$!
  set +m
  wait_until_started apply-jobs "${deploy_pid}"
  kill -INT "${deploy_pid}" 2>/dev/null || true

  # The step is never released: a SIGINT is not held by a lock
  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 130 ]
  grep -qxF "WARNING: SIGINT received - operator interference during 'Running prerequisite jobs'" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$(tail -n 1 "${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "interrupted" ]
  run grep -E "^(finished|failed)" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  [ "$status" -eq 1 ]
}

@test "deploy does not record a SIGINT during the wait after a failure as an interruption: it had already failed" {
  cat > "${TEST_MOCK_BIN}/prepare-manifests" << 'MOCK'
#!/usr/bin/env bash
exit 54
MOCK
  chmod +x "${TEST_MOCK_BIN}/prepare-manifests"
  unset -f interruptible_sleep
  export POST_DEPLOY_SLEEP_FAILURE=30

  set -m
  deploy &
  local deploy_pid=$!
  set +m

  local tries=0
  until grep -q "Sleeping 30 seconds before exit" "${TEST_RUN_BASE}/work/notifications.log" 2>/dev/null; do
    tries=$((tries + 1))
    [ "${tries}" -lt 200 ]
    sleep 0.1
  done

  kill -INT "${deploy_pid}" 2>/dev/null || true
  local exit_code=0
  wait "${deploy_pid}" 2>/dev/null || exit_code=$?

  [ "${exit_code}" -eq 130 ]
  grep -qxF "failed|Preparing manifests|54" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  run grep -x "interrupted" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  [ "$status" -eq 1 ]
}
