#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for notify-*-echo scripts.
# These are the built-in echo providers that output to stdout/stderr.
# Must work even when PPID=0 (container init process) or ps fails.

SCRIPTS_DIR="/kd/bin"

@test "notify-info-echo produces output with message" {
  run "${SCRIPTS_DIR}/notify-info-echo" "test message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"test message"* ]]
}

@test "notify-info-echo includes timestamp" {
  run "${SCRIPTS_DIR}/notify-info-echo" "test message"
  [ "$status" -eq 0 ]
  # ISO 8601 timestamp format: YYYY-MM-DDTHH:MM:SSZ
  [[ "$output" =~ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ]]
}

@test "notify-info-echo fails without message" {
  run "${SCRIPTS_DIR}/notify-info-echo"
  [ "$status" -eq 42 ]
}

@test "notify-error-echo produces output with message" {
  run "${SCRIPTS_DIR}/notify-error-echo" "error message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"error message"* ]]
}

@test "notify-error-echo includes ERROR label" {
  run "${SCRIPTS_DIR}/notify-error-echo" "error message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ERROR"* ]]
}

@test "notify-error-echo fails without message" {
  run "${SCRIPTS_DIR}/notify-error-echo"
  [ "$status" -eq 42 ]
}

@test "notify-warning-echo produces output with message" {
  run "${SCRIPTS_DIR}/notify-warning-echo" "warning message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning message"* ]]
}

@test "notify-warning-echo includes WARNING label" {
  run "${SCRIPTS_DIR}/notify-warning-echo" "warning message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"* ]]
}

@test "notify-warning-echo fails without message" {
  run "${SCRIPTS_DIR}/notify-warning-echo"
  [ "$status" -eq 42 ]
}

@test "alert-echo produces output with message" {
  run "${SCRIPTS_DIR}/alert-echo" "alert message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"alert message"* ]]
}

@test "alert-echo includes ALERT label" {
  run "${SCRIPTS_DIR}/alert-echo" "alert message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ALERT"* ]]
}

@test "alert-echo includes timestamp" {
  run "${SCRIPTS_DIR}/alert-echo" "alert message"
  [ "$status" -eq 0 ]
  # ISO 8601 timestamp format: YYYY-MM-DDTHH:MM:SSZ
  [[ "$output" =~ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ]]
}

@test "alert-echo fails without message" {
  run "${SCRIPTS_DIR}/alert-echo"
  [ "$status" -eq 42 ]
}

@test "log produces output with message" {
  run "${SCRIPTS_DIR}/log" "log message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"log message"* ]]
}

@test "log fails without message" {
  run "${SCRIPTS_DIR}/log"
  [ "$status" -eq 42 ]
}

# --- notify-* dispatcher scripts (fan out to providers) ---

@test "notify-info produces output with message" {
  run "${SCRIPTS_DIR}/notify-info" "info message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"info message"* ]]
}

@test "notify-info includes timestamp" {
  run "${SCRIPTS_DIR}/notify-info" "info message"
  [ "$status" -eq 0 ]
  [[ "$output" =~ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z ]]
}

@test "notify-info fails without message" {
  run "${SCRIPTS_DIR}/notify-info"
  [ "$status" -eq 42 ]
}

@test "notify-error produces output with message" {
  run "${SCRIPTS_DIR}/notify-error" "error message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"error message"* ]]
}

@test "notify-error includes ERROR label" {
  run "${SCRIPTS_DIR}/notify-error" "error message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ERROR"* ]]
}

@test "notify-error fails without message" {
  run "${SCRIPTS_DIR}/notify-error"
  [ "$status" -eq 42 ]
}

@test "notify-warning produces output with message" {
  run "${SCRIPTS_DIR}/notify-warning" "warning message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warning message"* ]]
}

@test "notify-warning includes WARNING label" {
  run "${SCRIPTS_DIR}/notify-warning" "warning message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"* ]]
}

@test "notify-warning fails without message" {
  run "${SCRIPTS_DIR}/notify-warning"
  [ "$status" -eq 42 ]
}

@test "alert produces output with message" {
  run "${SCRIPTS_DIR}/alert" "alert dispatch message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"alert dispatch message"* ]]
}

@test "alert includes ALERT label" {
  run "${SCRIPTS_DIR}/alert" "alert dispatch message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"ALERT"* ]]
}

@test "alert fails without message" {
  run "${SCRIPTS_DIR}/alert"
  [ "$status" -eq 42 ]
}

# Tests for PID 1 scenario (container init process)
# When a script runs as PID 1, PPID=0 which causes ps to fail
# These tests verify the scripts handle grandparent_pid=0 gracefully
# Note: Real entrypoint tests are in host-side/entrypoint-scripts.bats

@test "notify-info-echo works when run as container entrypoint" {
  # When run as PID 1, PPID=0, grandparent lookup fails
  # Simulate by calling from minimal process chain where grandparent is PID 1
  run bash -c 'exec bash -c "exec /kd/bin/notify-info-echo \"entrypoint test\""'
  [ "$status" -eq 0 ]
  [[ "$output" == *"entrypoint test"* ]]
}

@test "notify-error-echo works when run as container entrypoint" {
  run bash -c 'exec bash -c "exec /kd/bin/notify-error-echo \"entrypoint error\""'
  [ "$status" -eq 0 ]
  [[ "$output" == *"entrypoint error"* ]]
}

@test "notify-info works when run as container entrypoint" {
  run bash -c 'exec bash -c "exec /kd/bin/notify-info \"dispatcher test\""'
  [ "$status" -eq 0 ]
  [[ "$output" == *"dispatcher test"* ]]
}

@test "notify-error works when run as container entrypoint" {
  run bash -c 'exec bash -c "exec /kd/bin/notify-error \"dispatcher error\""'
  [ "$status" -eq 0 ]
  [[ "$output" == *"dispatcher error"* ]]
}

# Tests for validation scripts that use notify-* internally
# These should produce visible output even when they fail validation

@test "validate-environment produces error output when env vars missing" {
  # Unset required vars - validation SHOULD fail with visible error messages
  unset DEPLOY_MODE ENVIRONMENT ENVIRONMENT_TYPE VERSION TOKEN_DELIMITER_STYLE TOKEN_NAME_STYLE
  run bash -c 'exec /kd/bin/validate-environment'
  # Should fail (exit 44) but with visible output
  [ "$status" -ne 0 ]
  [[ "$output" == *"must be set"* ]]
}

@test "validate-container produces error output when mounts missing" {
  # No mounts configured - validation SHOULD fail with visible error messages
  export MOUNT_BASE_PATH="/nonexistent"
  run bash -c 'exec /kd/bin/validate-container'
  # Should fail but with visible output
  [ "$status" -ne 0 ]
  [[ "$output" == *"not found"* ]]
}

@test "notify-success-echo produces output with message" {
  run "${SCRIPTS_DIR}/notify-success-echo" "success message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"success message"* ]]
}

@test "notify-success-echo includes SUCCESS label" {
  run "${SCRIPTS_DIR}/notify-success-echo" "success message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"SUCCESS"* ]]
}

@test "notify-success-echo fails without message" {
  run "${SCRIPTS_DIR}/notify-success-echo"
  [ "$status" -eq 42 ]
}

@test "notify-failure-echo produces output with message" {
  run "${SCRIPTS_DIR}/notify-failure-echo" "failure message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"failure message"* ]]
}

@test "notify-failure-echo includes FAILURE label" {
  run "${SCRIPTS_DIR}/notify-failure-echo" "failure message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"FAILURE"* ]]
}

@test "notify-failure-echo fails without message" {
  run "${SCRIPTS_DIR}/notify-failure-echo"
  [ "$status" -eq 42 ]
}

# A dispatcher that took too long says so, with the seconds spelt out

@test "notify-info says how long it took and the threshold in seconds, spelt out, when it was too slow" {
  NOTIFY_TOO_SLOW_THRESHOLD=0 run "${SCRIPTS_DIR}/notify-info" "test message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"test message"* ]]
  [[ "$output" == *"WARNING: notify-info took 0 seconds (threshold: 0 seconds)"* ]]
}

@test "notify-warning says the same of itself" {
  NOTIFY_TOO_SLOW_THRESHOLD=0 run "${SCRIPTS_DIR}/notify-warning" "test message"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING: notify-warning took 0 seconds (threshold: 0 seconds)"* ]]
}

# Who called, on every line

# A script called a-script-of-ours that logs one line, in the dir given under
# a temp dir of its own
script_that_logs() {
  CALLER_DIR="$(mktemp -d)/$1"
  mkdir -p "${CALLER_DIR}"
  printf '#!/usr/bin/env bash\n/kd/bin/log "hello from it"\n' > "${CALLER_DIR}/a-script-of-ours"
  chmod +x "${CALLER_DIR}/a-script-of-ours"
}

A_LINE_FROM_IT='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z a-script-of-ours: +hello from it$'

@test "log names the script that called it, run by itself or handed to bash" {
  script_that_logs plain
  run "${CALLER_DIR}/a-script-of-ours"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ${A_LINE_FROM_IT} ]]
  run bash "${CALLER_DIR}/a-script-of-ours"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ${A_LINE_FROM_IT} ]]
}

@test "log names the script that called it when the path to it has a space in it" {
  script_that_logs "a dir with spaces"
  run "${CALLER_DIR}/a-script-of-ours"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ${A_LINE_FROM_IT} ]]
}

@test "a dispatcher names the script that called it" {
  script_that_logs plain
  printf '#!/usr/bin/env bash\n/kd/bin/notify-info "hello from it"\n' > "${CALLER_DIR}/a-script-of-ours"
  NOTIFY_ECHO_ONLY=true run "${CALLER_DIR}/a-script-of-ours"
  [ "$status" -eq 0 ]
  [[ "$output" =~ ${A_LINE_FROM_IT} ]]
}

# The time on every line

@test "log puts the time now on the line, in UTC" {
  local before after stamp
  TZ=UTC printf -v before '%(%Y-%m-%dT%H:%M:%SZ)T' -1
  run "${SCRIPTS_DIR}/log" "what time is it"
  TZ=UTC printf -v after '%(%Y-%m-%dT%H:%M:%SZ)T' -1
  [ "$status" -eq 0 ]
  stamp="${output%% *}"
  # Written this way they sort as text in the order they happened
  [[ ! "${stamp}" < "${before}" ]]
  [[ ! "${stamp}" > "${after}" ]]
}

# What a line costs
#
# The last pid given out is read before and after, with a builtin so that
# reading it starts nothing. Each process started takes the next one.

@test "log starts no process but itself" {
  local before after
  read -r before < /proc/sys/kernel/ns_last_pid
  "${SCRIPTS_DIR}/log" "one process" > /dev/null
  read -r after < /proc/sys/kernel/ns_last_pid
  [ "${after}" -eq "$(( before + 1 ))" ]
}

@test "every echo provider starts no process but itself" {
  local provider before after
  for provider in notify-info-echo notify-warning-echo notify-error-echo notify-success-echo notify-failure-echo alert-echo; do
    read -r before < /proc/sys/kernel/ns_last_pid
    "${SCRIPTS_DIR}/${provider}" "one process" > /dev/null 2>&1
    read -r after < /proc/sys/kernel/ns_last_pid
    echo "${provider}: ${before} to ${after}"
    [ "${after}" -eq "$(( before + 1 ))" ]
  done
}

@test "every dispatcher told to echo only starts no process but itself" {
  local dispatcher before after
  for dispatcher in notify-info notify-warning notify-error notify-success notify-failure alert; do
    read -r before < /proc/sys/kernel/ns_last_pid
    NOTIFY_ECHO_ONLY=true "${SCRIPTS_DIR}/${dispatcher}" "one process" > /dev/null 2>&1
    read -r after < /proc/sys/kernel/ns_last_pid
    echo "${dispatcher}: ${before} to ${after}"
    [ "${after}" -eq "$(( before + 1 ))" ]
  done
}

@test "every dispatcher starts itself and each of its providers, and nothing else" {
  local dispatcher provider providers before after
  for dispatcher in notify-info notify-warning notify-error notify-success notify-failure alert; do
    providers=0
    for provider in "${SCRIPTS_DIR}/${dispatcher}"-*; do
      if [[ -x "${provider}" ]]; then
        providers=$((providers + 1))
      fi
    done
    read -r before < /proc/sys/kernel/ns_last_pid
    "${SCRIPTS_DIR}/${dispatcher}" "a process each" > /dev/null 2>&1
    read -r after < /proc/sys/kernel/ns_last_pid
    echo "${dispatcher}: ${providers} providers, ${before} to ${after}"
    [ "${after}" -eq "$(( before + 1 + providers ))" ]
  done
}
