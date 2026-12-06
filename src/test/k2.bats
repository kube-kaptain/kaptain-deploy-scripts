#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for k2: kubectl for the scripts, locked to the environment's namespace,
# keeping a line for every call under the name of the script that made it.
#
# Every other test file has a stand-in for k2. These run the real one, with a
# stand-in for kubectl.

load test_helper

setup() {
  setup_test_dirs
  install_mock_kubectl
  # The real k2, not the stand-in every test is given
  rm "${TEST_MOCK_BIN}/k2"
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl"
  export ENVIRONMENT="run-omg"
  CALLS="${TEST_RUN_BASE}/work/audit/kubectl/calls.log"
  KUBECTL_LOG="${TEST_RUN_BASE}/work/kubectl-commands.log"
}

teardown() {
  teardown_test_dirs
}

@test "k2 runs kubectl in the environment's namespace with everything after the caller" {
  run k2 validate-manifests get pods -o wide --show-labels
  [ "$status" -eq 0 ]
  # The stand-in kubectl prints what it was given
  [ "$output" = "mock: -n run-omg get pods -o wide --show-labels" ]
}

@test "k2 never hands kubectl the caller" {
  run k2 validate-manifests get pods
  [ "$status" -eq 0 ]
  run grep -F "validate-manifests" "${KUBECTL_LOG}"
  [ "$status" -eq 1 ]
}

@test "k2 keeps a line for the call: when to the microsecond, who, and the whole command" {
  run k2 validate-manifests get --raw /api/v1
  [ "$status" -eq 0 ]
  [ "$(wc -l < "${CALLS}")" -eq 1 ]
  [[ "$(<"${CALLS}")" =~ ^[0-9]+[.,][0-9]{6}\ validate-manifests\ kubectl\ -n\ run-omg\ get\ --raw\ /api/v1$ ]]
}

@test "k2 adds a line for every call, each under its own caller, in the order they were made" {
  k2 claim-deploy get configmap run-omg-deploy-state -o json
  k2 validate-manifests get --raw /api/v1
  k2 apply-manifests apply --server-side -R -f /kd/work/stages/deploy/
  [ "$(cut -d' ' -f2- "${CALLS}")" = "claim-deploy kubectl -n run-omg get configmap run-omg-deploy-state -o json
validate-manifests kubectl -n run-omg get --raw /api/v1
apply-manifests kubectl -n run-omg apply --server-side -R -f /kd/work/stages/deploy/" ]
  [ "$(cut -d' ' -f1 "${CALLS}")" = "$(cut -d' ' -f1 "${CALLS}" | LC_ALL=C sort)" ]
}

@test "k2 passes on what kubectl prints and the exit code it ends with" {
  cat > "${TEST_MOCK_BIN}/kubectl" << 'MOCK'
#!/usr/bin/env bash
echo "from kubectl"
echo "an error from kubectl" >&2
exit 17
MOCK
  run k2 scan-images get pods
  [ "$status" -eq 17 ]
  [[ "$output" == *"from kubectl"* ]]
  [[ "$output" == *"an error from kubectl"* ]]
}

@test "k2 keeps its line before kubectl runs, so a call that fails is there too" {
  cat > "${TEST_MOCK_BIN}/kubectl" << 'MOCK'
#!/usr/bin/env bash
exit 1
MOCK
  run k2 scan-images get pods
  [ "$status" -eq 1 ]
  grep -q " scan-images kubectl -n run-omg get pods$" "${CALLS}"
}

@test "k2 writes under the work dir it is given, not a fixed one" {
  local elsewhere
  elsewhere="$(mktemp -d)"
  mkdir -p "${elsewhere}/work/audit/kubectl"
  RUN_BASE_PATH="${elsewhere}" run k2 scan-images get pods
  [ "$status" -eq 0 ]
  [ -s "${elsewhere}/work/audit/kubectl/calls.log" ]
  [ ! -e "${CALLS}" ]
  rm -rf "${elsewhere}"
}

@test "k2 fails, and runs no kubectl, when its audit dir is not there: init has to have run" {
  rmdir "${TEST_RUN_BASE}/work/audit/kubectl"
  run k2 scan-images get pods
  [ "$status" -ne 0 ]
  [ ! -e "${KUBECTL_LOG}" ]
}

@test "k2 starts no process but kubectl" {
  # The last pid given out, before and after: a subshell to read each, k2
  # itself, and nothing more. kubectl takes k2's place, so it is no new process.
  cat > "${TEST_MOCK_BIN}/kubectl" << 'MOCK'
#!/usr/bin/env bash
read -r last_pid < /proc/sys/kernel/ns_last_pid
echo "${last_pid} $$" > "${RUN_BASE_PATH}/work/pids-inside"
MOCK
  local before
  read -r before < /proc/sys/kernel/ns_last_pid
  "${SCRIPTS_DIR}/k2" scan-images get pods
  local last_inside pid_of_k2
  read -r last_inside pid_of_k2 < "${TEST_RUN_BASE}/work/pids-inside"
  # k2 was the one process started, and by the time kubectl ran in its place
  # no other had been
  [ "${pid_of_k2}" -eq "$(( before + 1 ))" ]
  [ "${last_inside}" -eq "${pid_of_k2}" ]
}

# The scripts that use it

# Every line of a script of ours that calls one of the commands given, without
# the comments: <script>:<line number>:<line>
calls_of() {
  local pattern="$1"
  local script
  for script in "${SCRIPTS_DIR}"/* "${SCRIPTS_DIR}"/lib/*.bash; do
    [[ -f "${script}" ]] || continue
    grep -nE "(^|[[:space:](!|&;\`]|\\\$\\()(${pattern}) " "${script}" \
      | grep -vE '^[0-9]+:[[:space:]]*#' \
      | sed "s|^|${script#"${SCRIPTS_DIR}/"}:|" || true
  done
}

@test "k2: every script that calls it or apply2 gives its own name as the caller" {
  local found=0
  local script line caller
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    found=$((found + 1))
    script="${line%%:*}"
    caller=$(sed -E 's/.*(^|[^a-z0-9-])(k2|apply2|apply-force2) ("\$\{0##\*\/\}"|[^ ]+) .*/\3/' <<< "${line}")
    if [[ "${script}" == lib/* ]]; then
      # A library is whichever script sourced it
      [ "${caller}" = '"${0##*/}"' ] || { echo "${line}"; false; }
    elif [[ "${script}" == "apply2" || "${script}" == "apply-force2" ]]; then
      # These hand on the caller they were given
      [ "${caller}" = '"$1"' ] || { echo "${line}"; false; }
    else
      [ "${caller}" = "${script}" ] || { echo "${line}"; false; }
    fi
  done < <(calls_of 'k2|apply2|apply-force2')
  [ "${found}" -gt 40 ]
}

# Every line of a script of ours that runs apply or apply-force as a command:
# at the start of a line, or straight after what can come before a command. The
# word apply is also a thing kubectl is told to do, and turns up in messages,
# and neither of those is a call.
runs_of_apply() {
  local script
  for script in "${SCRIPTS_DIR}"/* "${SCRIPTS_DIR}"/lib/*.bash; do
    [[ -f "${script}" ]] || continue
    grep -nE '(^[[:space:]]*|(if|then|do|else|!|\|\||&&|;|\$\()[[:space:]]*)(apply|apply-force) ' "${script}" \
      | grep -vE '^[0-9]+:[[:space:]]*#' \
      | sed "s|^|${script#"${SCRIPTS_DIR}/"}:|" || true
  done
}

@test "k2: no script calls k, apply or apply-force, which are for use by hand" {
  local line script
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    script="${line%%:*}"
    # apply and apply-force are themselves for use by hand, and go through k
    if [[ "${script}" == "apply" || "${script}" == "apply-force" ]]; then
      continue
    fi
    echo "${line}"
    false
  done < <(calls_of 'k'; runs_of_apply)
}

@test "k2: the search for calls of the commands for use by hand finds one when there is one" {
  # A script that does what no script should, to see the test above would say so
  local real="${SCRIPTS_DIR}"
  SCRIPTS_DIR="$(mktemp -d)"
  mkdir "${SCRIPTS_DIR}/lib"
  printf '#!/usr/bin/env bash\nif ! k get pods; then\n  apply "${dir}"\nfi\n# k get pods, in a comment\necho "by hand: apply-force ${dir}"\nk2 offender apply --server-side -f x\n' > "${SCRIPTS_DIR}/offender"
  [ "$( (calls_of 'k'; runs_of_apply) | wc -l)" -eq 2 ]
  rm -rf "${SCRIPTS_DIR}"
  SCRIPTS_DIR="${real}"
}
