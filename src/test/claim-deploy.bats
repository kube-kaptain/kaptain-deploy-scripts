#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for claim-deploy: a deploy takes the deploy state for itself, in one
# write only one deploy can win, waits for another already in flight, and
# stands down on a version that has already finished when told not to redeploy.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  install_mock_clock
  install_mock_sleep_that_moves_the_clock
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl"
  clock_reads 1000
  export ENVIRONMENT="run-omg"
  export ENVIRONMENT_TYPE="env"
  export VERSION="1.2.3"
  export HOSTNAME="run-omg-this1"
  ANSWER="${TEST_RUN_BASE}/work/deploy-state/already-finished"
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  LOG="${TEST_RUN_BASE}/work/container.log"
  SENT="${TEST_RUN_BASE}/work/notifications.log"
  SLEEPS="${TEST_RUN_BASE}/work/sleeps.log"
  GET="get configmap run-omg-deploy-state -o json"
  PATCH="patch configmap run-omg-deploy-state --type merge -p"
  WHEN='"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"'
  # What a claim writes, after the version it is conditional on
  STARTED="\"data\":\{\"version\":\"1\.2\.3\",\"state\":\"deploying\",\"phase\":\"Pre-validation\",\"lock\":null,\"holder\":\"run-omg-this1\",\"started\":${WHEN},\"updated\":${WHEN},\"failed-phase\":null,\"exit-code\":null\}"
  WAITING="INFO: Another deploy of run-omg is in flight (version 1.2.2, pod run-omg-other) - waiting up to 86400 seconds for it to finish
To stop waiting sooner, when that pod is gone for good:
  kubectl -n run-omg patch configmap run-omg-deploy-state --type merge -p '{\"data\":{\"state\":\"interrupted\"}}'"
}

teardown() {
  teardown_test_dirs
}

# The one claim a call made
the_claim() {
  [ "$(grep -c "^patch " "${K_LOG}")" -eq 1 ]
  grep "^patch " "${K_LOG}"
}

# Taking it

@test "claim-deploy takes a deploy state nobody holds: deploying, in the phase given, with this pod as holder, on the version it read" {
  deploy_state_holds run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [[ "$(the_claim)" =~ ^${PATCH}\ \{\"metadata\":\{\"resourceVersion\":\"7\"\},${STARTED}\}$ ]]
  [ "$(sed -n 1p "${K_LOG}")" = "${GET}" ]
  [ "$(wc -l < "${K_LOG}")" -eq 2 ]
}

@test "claim-deploy says nothing in chat and waits for nothing when nobody holds it" {
  deploy_state_holds run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ ! -e "${SENT}" ]
  [ ! -e "${SLEEPS}" ]
}

@test "claim-deploy takes it whatever way the last deploy ended" {
  local state
  for state in stable failed interrupted; do
    rm -f "${K_LOG}"
    deploy_state_holds run-omg "${state}" 1.2.2
    run claim-deploy "Pre-validation"
    [ "$status" -eq 0 ]
    the_claim > /dev/null
  done
}

@test "claim-deploy makes the deploy state for the first deploy of all, as this environment, then claims it" {
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "${K_LOG}")" = "${GET}" ]
  [ "$(sed -n 2p "${K_LOG}")" = "apply --server-side --field-manager=kaptain/env/run-omg -R -f ${TEST_RUN_BASE}/work/deploy-state/configmap-deploy-state.yaml" ]
  [ "$(sed -n 3p "${K_LOG}")" = "${GET}" ]
  [[ "$(sed -n 4p "${K_LOG}")" =~ ^${PATCH}\ \{\"metadata\":\{\"resourceVersion\":\"1\"\},${STARTED}\}$ ]]
  [ "$(wc -l < "${K_LOG}")" -eq 4 ]
}

@test "claim-deploy takes its own claim straight back in a container restarted in the same pod" {
  deploy_state_holds run-omg deploying 1.2.3 run-omg-this1
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  the_claim > /dev/null
  [ ! -e "${SENT}" ]
  [ ! -e "${SLEEPS}" ]
}

# Only one can win

@test "claim-deploy looks again when its claim is refused because something wrote first, and takes it if it is still free" {
  deploy_state_holds run-omg stable 1.2.2
  deploy_state_claim_is_refused 1
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(cut -d' ' -f1 "${K_LOG}" | tr '\n' ' ')" = "get patch get patch " ]
  grep -qF "The deploy state changed between reading it and claiming it, looking again" "${LOG}"
  [ ! -e "${SENT}" ]
}

@test "claim-deploy that lost to another deploy finds it in flight on looking again, and waits for it" {
  export DEPLOY_CLAIM_WAIT=10
  # Read free once, then held by the deploy that won the write
  deploy_state_holds run-omg stable 1.2.2
  deploy_state_then 1 run-omg deploying 1.2.2 run-omg-other none
  deploy_state_claim_is_refused 1
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  # Looked, claimed and lost, looked again and found it held, waited out the
  # limit over two more looks, then took over
  [ "$(cut -d' ' -f1 "${K_LOG}" | tr '\n' ' ')" = "get patch get get get patch " ]
  [ "$(sed -n 1p "${SENT}")" = "INFO: Another deploy of run-omg is in flight (version 1.2.2, pod run-omg-other) - waiting up to 10 seconds for it to finish" ]
  [ "$(tr '\n' ' ' < "${SLEEPS}")" = "5 5 " ]
}

# Waiting for one already in flight

@test "claim-deploy waits for a deploy in flight under another pod, saying so once and how to stop waiting, then starts when it ends" {
  deploy_state_holds run-omg deploying 1.2.2 run-omg-other none
  deploy_state_then 3 run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "${WAITING}
INFO: Prior message repeated 2 times over 15 seconds
INFO: The other deploy has finished - starting" ]
  the_claim > /dev/null
  [ "$(tr '\n' ' ' < "${SLEEPS}")" = "5 5 5 " ]
}

@test "claim-deploy claims nothing while it waits" {
  deploy_state_holds run-omg deploying 1.2.2 run-omg-other none
  deploy_state_then 3 run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  # Three looks that found it held, a fourth that found it free, then the claim
  [ "$(cut -d' ' -f1 "${K_LOG}" | tr '\n' ' ')" = "get get get get patch " ]
}

@test "claim-deploy looks every 5 seconds for the first minute, then 10, then 20, then 40 from there on" {
  deploy_state_holds run-omg deploying 1.2.2 run-omg-other none
  deploy_state_then 24 run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(tr '\n' ' ' < "${SLEEPS}")" = "5 5 5 5 5 5 5 5 5 5 5 5 10 10 10 10 10 10 20 20 20 40 40 40 " ]
}

@test "claim-deploy takes its pause, how long before it doubles and how many times from the environment" {
  export DEPLOY_CLAIM_POLL=2
  export DEPLOY_CLAIM_POLL_DOUBLE_AFTER=4
  export DEPLOY_CLAIM_POLL_DOUBLES=1
  deploy_state_holds run-omg deploying 1.2.2 run-omg-other none
  deploy_state_then 4 run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(tr '\n' ' ' < "${SLEEPS}")" = "2 2 4 4 " ]
}

@test "claim-deploy takes over when the other deploy has not ended within the limit, never pausing past it" {
  export DEPLOY_CLAIM_WAIT=12
  deploy_state_holds run-omg deploying 1.2.2 run-omg-other none
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(tr '\n' ' ' < "${SLEEPS}")" = "5 5 2 " ]
  [ "$(sed -n 1p "${SENT}")" = "INFO: Another deploy of run-omg is in flight (version 1.2.2, pod run-omg-other) - waiting up to 12 seconds for it to finish" ]
  [ "$(tail -n 2 "${SENT}")" = "INFO: Prior message repeated 2 times over 12 seconds
INFO: The other deploy has not finished after 12 seconds - taking over" ]
  the_claim > /dev/null
  run grep -F "has finished - starting" "${SENT}"
  [ "$status" -eq 1 ]
}

@test "claim-deploy waits a day by default" {
  deploy_state_holds run-omg deploying 1.2.2 run-omg-other none
  deploy_state_then 1 run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "${SENT}")" = "INFO: Another deploy of run-omg is in flight (version 1.2.2, pod run-omg-other) - waiting up to 86400 seconds for it to finish" ]
}

# A version that has already finished

@test "claim-deploy told not to redeploy claims nothing for this version finished and stable, and leaves when it finished for deploy to read" {
  export DEPLOY_VERSION_FINISHED_REDEPLOY=false
  deploy_state_holds run-omg stable 1.2.3 "" 1.2.3 2026-11-29T10:16:20Z
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(<"${ANSWER}")" = "2026-11-29T10:16:20Z" ]
  [ "$(<"${K_LOG}")" = "${GET}" ]
  grep -qF "Version 1.2.3 already finished deploying at 2026-11-29T10:16:20Z" "${LOG}"
  [ ! -e "${SENT}" ]
}

@test "claim-deploy redeploys a version that has already finished unless told not to" {
  deploy_state_holds run-omg stable 1.2.3
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
  the_claim > /dev/null
  export DEPLOY_VERSION_FINISHED_REDEPLOY=true
  rm "${K_LOG}"
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
  the_claim > /dev/null
}

@test "claim-deploy told not to redeploy still claims when the last version to finish is another one" {
  export DEPLOY_VERSION_FINISHED_REDEPLOY=false
  deploy_state_holds run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
  the_claim > /dev/null
}

@test "claim-deploy told not to redeploy still claims for this version when a later run of it did not end stable, so it can try again" {
  export DEPLOY_VERSION_FINISHED_REDEPLOY=false
  local state
  for state in failed interrupted; do
    rm -f "${K_LOG}"
    deploy_state_holds run-omg "${state}" 1.2.3
    run claim-deploy "Pre-validation"
    [ "$status" -eq 0 ]
    [ ! -e "${ANSWER}" ]
    the_claim > /dev/null
  done
}

@test "claim-deploy told not to redeploy waits for a deploy of this version in flight, then stands down when that one finishes it" {
  export DEPLOY_VERSION_FINISHED_REDEPLOY=false
  deploy_state_holds run-omg deploying 1.2.3 run-omg-other none
  deploy_state_then 2 run-omg stable 1.2.3 "" 1.2.3 2026-11-29T10:16:20Z
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ "$(<"${ANSWER}")" = "2026-11-29T10:16:20Z" ]
  run grep "^patch " "${K_LOG}"
  [ "$status" -eq 1 ]
  run grep -F "has finished - starting" "${SENT}"
  [ "$status" -eq 1 ]
}

@test "claim-deploy takes away an earlier answer that this version had finished" {
  mkdir -p "$(dirname "${ANSWER}")"
  echo "2026-11-28T08:00:00Z" > "${ANSWER}"
  deploy_state_holds run-omg stable 1.2.2
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  [ ! -e "${ANSWER}" ]
}

# Never failing the deploy

@test "claim-deploy waits for nothing and deploys as normal when the deploy state cannot be read, still trying to say it has started" {
  deploy_state_holds run-omg deploying 1.2.2 run-omg-other none
  cluster_fails get
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  grep -qF "Could not read the deploy state in ConfigMap run-omg-deploy-state, so waiting for no other deploy and deploying as normal" "${LOG}"
  [ ! -e "${SLEEPS}" ]
  [ ! -e "${SENT}" ]
  # The write it still tries carries no version: there was none to read
  [[ "$(the_claim)" =~ ^${PATCH}\ \{${STARTED}\}$ ]]
}

@test "claim-deploy carries on without a deploy state when it cannot be made" {
  cluster_fails apply
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  grep -qF "Could not make the deploy state ConfigMap run-omg-deploy-state, carrying on without it" "${LOG}"
  run grep "^patch " "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "claim-deploy carries on when its claim is refused for any other reason, and does not go round again" {
  deploy_state_holds run-omg stable 1.2.2
  touch "${TEST_RUN_BASE}/work/mock-k-cluster/patch-fails"
  run claim-deploy "Pre-validation"
  [ "$status" -eq 0 ]
  grep -qF "Could not record in ConfigMap run-omg-deploy-state that this deploy has started, carrying on" "${LOG}"
  [ "$(cut -d' ' -f1 "${K_LOG}" | tr '\n' ' ')" = "get patch " ]
  [ ! -e "${SENT}" ]
}

@test "claim-deploy fails only on being called wrongly" {
  run claim-deploy
  [ "$status" -eq 42 ]
  run claim-deploy "Pre-validation" extra
  [ "$status" -eq 42 ]
  [ ! -e "${K_LOG}" ]
}
