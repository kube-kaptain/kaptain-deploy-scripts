#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for clean-up-namespaced: what is in our own namespace and not declared
# is named under the dry run policy and removed under the enabled one.
#
# The files clean-up-preparation would have written are written here by hand,
# so each test says exactly what is eligible and what is declared.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl" "${TEST_RUN_BASE}/work/cleanup"
  export ENVIRONMENT="run-omg"
  export ENVIRONMENT_TYPE="env"
  CLEANUP="${TEST_RUN_BASE}/work/cleanup"
  WORKING="${CLEANUP}/namespaced"
  CLUSTER="${TEST_RUN_BASE}/work/mock-k-cluster"
  SENT="${TEST_RUN_BASE}/work/notifications.log"
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  POLICY_FILE="${CLEANUP}/cleanup-policy.yaml"
  cat > "${CLEANUP}/eligible-namespaced" << 'EOF'
Deployment|apps|deployments.apps|namespaced|true
PersistentVolumeClaim||persistentvolumeclaims|namespaced|true
Pod||pods|namespaced|true
ReplicaSet|apps|replicasets.apps|namespaced|true
ServiceAccount||serviceaccounts|namespaced|true
Service||services|namespaced|true
Widget|example.org|widgets.example.org|namespaced|true
EOF
  : > "${CLEANUP}/declared-namespaced"
  # Something is always declared: with nothing, the script refuses
  declared Deployment apps api
  policy dryrun
}

teardown() {
  teardown_test_dirs
}

# Our clean up policy: dryrun or enabled, then any lines of
# additionalResources, written as YAML list items
policy() {
  {
    printf 'apiVersion: kaptain.org/1.39\nkind: kubernetes-run-environment\nspec:\n  main:\n    environment:\n      cleanUp:\n        policy: %s\n' "$1"
    if [[ $# -gt 1 ]]; then
      printf '        additionalResources:\n'
      shift
      local line
      for line in "$@"; do
        printf '          %s\n' "${line}"
      done
    fi
  } > "${POLICY_FILE}"
}

# Something declared: its kind, API group and name
declared() {
  echo "$1|$2|$3|$3/${1,,}.yaml" >> "${CLEANUP}/declared-namespaced"
}

# Something in the namespace: its kind, its apiVersion and its name. In front
# of it: OWNED=true is one something else made, LABELS=key=value,key=value the
# labels it carries, ANNOTATIONS=key,key the annotations it carries and
# VOLUME=<name> the volume a claim is bound to.
live() {
  local kind="$1"
  local api_version="$2"
  local name="$3"
  local owner=""
  if [[ "${OWNED:-false}" == "true" ]]; then
    owner=',"ownerReferences":[{"kind":"Something","name":"else"}]'
  fi
  local labels=""
  local pair
  if [[ -n "${LABELS:-}" ]]; then
    for pair in ${LABELS//,/ }; do
      labels+="${labels:+,}\"${pair%%=*}\":\"${pair#*=}\""
    done
    labels=",\"labels\":{${labels}}"
  fi
  local annotations=""
  if [[ -n "${ANNOTATIONS:-}" ]]; then
    for pair in ${ANNOTATIONS//,/ }; do
      annotations+="${annotations:+,}\"${pair}\":\"a value, with | and more\""
    done
    annotations=",\"annotations\":{${annotations}}"
  fi
  local spec='{}'
  if [[ -n "${VOLUME:-}" ]]; then
    spec="{\"volumeName\":\"${VOLUME}\"}"
  fi
  mkdir -p "${CLUSTER}/namespace"
  printf '{"apiVersion":"%s","kind":"%s","metadata":{"name":"%s"%s%s%s},"spec":%s}' \
    "${api_version}" "${kind}" "${name}" "${owner}" "${labels}" "${annotations}" "${spec}" \
    > "${CLUSTER}/namespace/${kind}-${api_version//\//_}-${name}"
}

# A volume and what happens to it when its claim goes: Retain or Delete
volume() {
  mkdir -p "${CLUSTER}/volumes"
  printf '{"kind":"PersistentVolume","metadata":{"name":"%s"},"spec":{"persistentVolumeReclaimPolicy":"%s"}}' "$1" "$2" > "${CLUSTER}/volumes/$1"
}

# Files of resources never removed of the test's own: what ships, and one more
with_more_exclusions() {
  export CLEAN_UP_EXCLUDED_RESOURCES_DIR="${TEST_RUN_BASE}/excluded-resources"
  mkdir -p "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}"
  cp "${SCRIPTS_DIR}/data/clean-up-excluded-resources/default.txt" "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}/"
  printf '%s\n' "$@" > "${CLEAN_UP_EXCLUDED_RESOURCES_DIR}/ours.txt"
}

# Saying and doing

@test "clean-up-namespaced says what it would remove under the dry run policy, sorted, and removes nothing" {
  live Service v1 old-api
  live Deployment apps/v1 old-api
  live Deployment apps/v1 api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Deployment old-api
  Service old-api" ]
  run grep -- "^delete " "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "clean-up-namespaced removes the same things under the enabled policy, by the name kubectl has for each kind, and says it has" {
  policy enabled
  live Service v1 old-api
  live Deployment apps/v1 old-api
  live Widget example.org/v1alpha1 stray
  live Deployment apps/v1 api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Deployment old-api
  Service old-api
  Widget stray" ]
  [ "$(grep -- "^delete " "${K_LOG}")" = "delete deployments.apps old-api --timeout=120s
delete services old-api --timeout=120s
delete widgets.example.org stray --timeout=120s" ]
}

@test "clean-up-namespaced goes by the dry run policy when ours sets none" {
  printf 'apiVersion: kaptain.org/1.39\nkind: kubernetes-run-environment\nspec:\n  main:\n    environment: {}\n' > "${POLICY_FILE}"
  live Service v1 old-api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [[ "$output" == *"Clean up would remove (dry run):"* ]]
  run grep -- "^delete " "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "clean-up-namespaced says nothing in chat when there is nothing to remove" {
  policy enabled
  live Deployment apps/v1 api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ ! -e "${SENT}" ]
  grep -qF "Clean up found nothing to remove in the namespace (policy enabled)" "${TEST_RUN_BASE}/work/container.log"
}

@test "clean-up-namespaced asks once, for the eligible kinds and no others" {
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${K_LOG}")" = "get deployments.apps,persistentvolumeclaims,pods,replicasets.apps,serviceaccounts,services,widgets.example.org -o json" ]
}

@test "clean-up-namespaced takes no notice of something of a kind it did not ask for" {
  policy enabled
  live ConfigMap v1 not-asked-for
  live Service v1 stray
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Service stray" ]
}

@test "clean-up-namespaced takes how long a delete may take from the environment" {
  export CLEAN_UP_DELETE_TIMEOUT=7
  policy enabled
  live Service v1 old-api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  grep -qxF -- "delete services old-api --timeout=7s" "${K_LOG}"
}

@test "clean-up-namespaced keeps its working: what was live, what a rule kept and the candidates" {
  live Service v1 old-api
  live ServiceAccount v1 default
  OWNED=true live Pod v1 api-7c9d8f5b6-x2k4q
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${WORKING}/candidates")" = "Service|old-api|services" ]
  [ "$(<"${WORKING}/left-alone")" = "Pod|api-7c9d8f5b6-x2k4q|owned by Something else
ServiceAccount|default|every namespace has one (default.txt)" ]
  grep -qF "Pod|v1|api-7c9d8f5b6-x2k4q|Something else|" "${WORKING}/live"
  grep -qF "Service|v1|old-api||" "${WORKING}/live"
}

@test "clean-up-namespaced lists on the console, in one message, everything it left alone that was not declared, and why" {
  policy dryrun "- kind: Service" "  name: envoy-gateway"
  volume pv-doomed Delete
  declared Service "" api
  live Deployment apps/v1 api
  live Service v1 api
  OWNED=true live ReplicaSet apps/v1 api-7c9d8f5b6
  OWNED=true live Pod v1 api-7c9d8f5b6-x2k4q
  live ServiceAccount v1 default
  live Service v1 envoy-gateway
  VOLUME=pv-doomed live PersistentVolumeClaim v1 data-old-db-0
  live Service v1 stray
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [[ "$(<"${TEST_RUN_BASE}/work/container.log")" == *"LOG: Clean up left alone in the namespace: 5
  PersistentVolumeClaim data-old-db-0: removing it could destroy its data: volume pv-doomed, reclaim policy Delete
  Pod api-7c9d8f5b6-x2k4q: owned by Something else
  ReplicaSet api-7c9d8f5b6: owned by Something else
  ServiceAccount default: every namespace has one (default.txt)
  Service envoy-gateway: listed in cleanUp.additionalResources"* ]]
  run grep -F "left alone" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
  run grep -E "(Deployment|Service) api:" "${TEST_RUN_BASE}/work/container.log"
  [ "$status" -eq 1 ]
}

@test "clean-up-namespaced logs nothing of the sort when it left nothing alone but what is declared" {
  live Deployment apps/v1 api
  live Service v1 stray
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  run grep -F "Clean up left alone" "${TEST_RUN_BASE}/work/container.log"
  [ "$status" -ne 0 ]
}

# What is never a candidate

@test "clean-up-namespaced leaves alone what is declared, whatever else of that kind is not" {
  declared Service "" api
  live Service v1 api
  live Service v1 stray
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Service stray" ]
}

@test "clean-up-namespaced does not take something for a declared thing of the same kind name in another API group" {
  cat >> "${CLEANUP}/eligible-namespaced" << 'EOF'
Deployment|example.org|deployments.example.org|namespaced|true
EOF
  live Deployment apps/v1 api
  live Deployment example.org/v1 api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${WORKING}/candidates")" = "Deployment|api|deployments.example.org" ]
}

@test "clean-up-namespaced leaves alone anything something else owns" {
  OWNED=true live ReplicaSet apps/v1 api-7c9d8f5b6
  OWNED=true live Pod v1 api-7c9d8f5b6-x2k4q
  live Pod v1 hand-made
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Pod hand-made" ]
}

@test "clean-up-namespaced leaves alone the default ServiceAccount, and no other" {
  live ServiceAccount v1 default
  live ServiceAccount v1 leftover
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  ServiceAccount leftover" ]
}

@test "clean-up-namespaced leaves alone what another file of resources never removed names, by name, label or annotation" {
  with_more_exclusions "Service||name|legacy-*|kept for the old system" \
    "Service||label|app.kubernetes.io/managed-by=envoy-gateway|made by envoy gateway" \
    "Pod||label|keep|somebody asked" \
    "Pod||annotation|example.org/keep|somebody asked"
  live Service v1 legacy-api
  LABELS=app.kubernetes.io/managed-by=envoy-gateway,tier=edge live Service v1 gateway
  LABELS=app.kubernetes.io/managed-by=someone-else live Service v1 not-the-gateway
  LABELS=keep=whatever live Pod v1 labelled
  ANNOTATIONS=other.org/thing,example.org/keep live Pod v1 annotated
  ANNOTATIONS=other.org/thing live Pod v1 not-annotated
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Pod not-annotated
  Service not-the-gateway" ]
  [ "$(<"${WORKING}/left-alone")" = "Pod|annotated|somebody asked (ours.txt)
Pod|labelled|somebody asked (ours.txt)
Service|gateway|made by envoy gateway (ours.txt)
Service|legacy-api|kept for the old system (ours.txt)" ]
}

# What our policy says to leave alone

@test "clean-up-namespaced leaves alone what the policy lists by name" {
  policy dryrun "- kind: Service" "  name: envoy-gateway"
  live Service v1 envoy-gateway
  live Service v1 stray
  live Deployment apps/v1 envoy-gateway
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Deployment envoy-gateway
  Service stray" ]
  [ "$(<"${WORKING}/left-alone")" = "Service|envoy-gateway|listed in cleanUp.additionalResources" ]
}

@test "clean-up-namespaced leaves alone what the policy lists by a glob" {
  policy dryrun "- kind: Service" "  name: \"cert-manager-*\"" "- kind: Pod" "  name: \"probe-??\""
  live Service v1 cert-manager-webhook
  live Service v1 cert-manager-cainjector
  live Service v1 not-cert-manager-thing
  live Pod v1 probe-01
  live Pod v1 probe-001
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Pod probe-001
  Service not-cert-manager-thing" ]
}

@test "clean-up-namespaced leaves alone what the policy lists by labels, when it carries every one of them" {
  policy dryrun "- kind: Deployment" "  labelSelector:" "    matchLabels:" "      app.kubernetes.io/managed-by: envoy-gateway" "      tier: edge"
  LABELS=app.kubernetes.io/managed-by=envoy-gateway,tier=edge,extra=one live Deployment apps/v1 gateway-both
  LABELS=app.kubernetes.io/managed-by=envoy-gateway live Deployment apps/v1 gateway-one
  live Deployment apps/v1 gateway-none
  LABELS=app.kubernetes.io/managed-by=envoy-gateway,tier=edge live Service v1 gateway-both
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Deployment gateway-none
  Deployment gateway-one
  Service gateway-both" ]
}

# Claims

@test "clean-up-namespaced removes a claim whose volume is kept when the claim goes" {
  policy enabled
  volume pv-retained Retain
  VOLUME=pv-retained live PersistentVolumeClaim v1 data-old-db-0
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  PersistentVolumeClaim data-old-db-0" ]
  grep -qxF -- "delete persistentvolumeclaims data-old-db-0 --timeout=120s" "${K_LOG}"
}

@test "clean-up-namespaced leaves alone a claim whose volume would be deleted with it, and says so beside what it removes" {
  policy enabled
  volume pv-doomed Delete
  VOLUME=pv-doomed live PersistentVolumeClaim v1 data-old-db-0
  live Service v1 old-api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Service old-api
Left alone, removing it could destroy its data:
  PersistentVolumeClaim data-old-db-0" ]
  run grep -- "^delete persistentvolumeclaims" "${K_LOG}"
  [ "$status" -eq 1 ]
  [ "$(<"${WORKING}/left-alone")" = "PersistentVolumeClaim|data-old-db-0|removing it could destroy its data: volume pv-doomed, reclaim policy Delete" ]
}

@test "clean-up-namespaced says the same of such a claim in a dry run" {
  volume pv-doomed Delete
  VOLUME=pv-doomed live PersistentVolumeClaim v1 data-old-db-0
  live Service v1 old-api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Service old-api
Left alone, removing it could destroy its data:
  PersistentVolumeClaim data-old-db-0" ]
}

@test "clean-up-namespaced says a claim was left alone even when there is nothing to remove" {
  policy enabled
  volume pv-doomed Delete
  VOLUME=pv-doomed live PersistentVolumeClaim v1 data-old-db-0
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Left alone, removing it could destroy its data:
  PersistentVolumeClaim data-old-db-0" ]
}

@test "clean-up-namespaced leaves alone a claim whose volume it cannot read, or that has none" {
  policy enabled
  VOLUME=pv-unreadable live PersistentVolumeClaim v1 data-old-db-0
  live PersistentVolumeClaim v1 data-old-db-1
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  run grep -- "^delete " "${K_LOG}"
  [ "$status" -eq 1 ]
  [ "$(<"${WORKING}/left-alone")" = "PersistentVolumeClaim|data-old-db-0|removing it could destroy its data: volume pv-unreadable, reclaim policy not known
PersistentVolumeClaim|data-old-db-1|removing it could destroy its data: volume none, reclaim policy not known" ]
}

# Failing

@test "clean-up-namespaced tries every delete, then fails saying what went and what did not" {
  policy enabled
  live Service v1 goes
  live Service v1 stuck
  live Deployment apps/v1 goes-too
  mkdir -p "${CLUSTER}/delete-fails"
  touch "${CLUSTER}/delete-fails/stuck"
  run clean-up-namespaced
  [ "$status" -eq 65 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Deployment goes-too
  Service goes
ERROR: Clean up could not remove:
  Service stuck
Inspect ${WORKING}/delete.log" ]
  grep -qF "timed out waiting for the condition on services/stuck" "${WORKING}/delete.log"
}

@test "clean-up-namespaced fails when clean up has not been prepared" {
  rm "${CLEANUP}/eligible-namespaced"
  run clean-up-namespaced
  [ "$status" -eq 42 ]
  [[ "$output" == *"Clean up has not been prepared, clean-up-preparation has to run first"* ]]
  [ ! -e "${K_LOG}" ]
}

@test "clean-up-namespaced fails when there is no policy to go by" {
  rm "${POLICY_FILE}"
  run clean-up-namespaced
  [ "$status" -eq 42 ]
  [[ "$output" == *"No clean up policy to go by, validate-container has to run first"* ]]
  [ ! -e "${K_LOG}" ]
}

# A policy that is not a good one never removes anything
#
# Each of these has something in the namespace that an enabled policy would
# remove, so that removing nothing is the thing being shown.

# Nothing was removed, and the stray was only named
only_a_dry_run() {
  [ "$status" -eq 0 ]
  [[ "$output" == *"Clean up would remove (dry run):
  Service stray"* ]]
  run grep -- "^delete " "${K_LOG}"
  [ "$status" -eq 1 ]
}

# The step failed before asking the cluster anything at all
stopped_before_the_cluster() {
  [ "$status" -eq 42 ]
  [ ! -e "${K_LOG}" ]
}

@test "clean-up-namespaced removes nothing when the policy file is empty" {
  live Service v1 stray
  : > "${POLICY_FILE}"
  run clean-up-namespaced
  only_a_dry_run
}

@test "clean-up-namespaced removes nothing when the policy file holds only whitespace, or only a comment" {
  live Service v1 stray
  printf '   \n\n' > "${POLICY_FILE}"
  run clean-up-namespaced
  only_a_dry_run
  rm -rf "${WORKING}" "${SENT}" "${K_LOG}"
  printf '# policy: enabled\n' > "${POLICY_FILE}"
  run clean-up-namespaced
  only_a_dry_run
}

@test "clean-up-namespaced removes nothing when the policy file is a bare string and not a document" {
  live Service v1 stray
  printf 'enabled\n' > "${POLICY_FILE}"
  run clean-up-namespaced
  only_a_dry_run
}

@test "clean-up-namespaced removes nothing when cleanUp is there in the wrong shape" {
  live Service v1 stray
  printf 'spec:\n  main:\n    environment:\n      cleanUp: enabled\n' > "${POLICY_FILE}"
  run clean-up-namespaced
  only_a_dry_run
}

@test "clean-up-namespaced removes nothing when enabled is said anywhere but where the policy is read from" {
  live Service v1 stray
  printf 'policy: enabled\nspec:\n  policy: enabled\n  main:\n    policy: enabled\n    cleanUp:\n      policy: enabled\n    environment:\n      policy: enabled\n      cleanup:\n        policy: enabled\n' > "${POLICY_FILE}"
  run clean-up-namespaced
  only_a_dry_run
}

@test "clean-up-namespaced removes nothing, and says the policy could not be read, when the policy file is corrupt" {
  live Service v1 stray
  printf 'spec: [unclosed\n  main: {\n        policy: enabled\n' > "${POLICY_FILE}"
  run clean-up-namespaced
  [[ "$output" == *"Could not read the clean up policy, so nothing is removed: ${POLICY_FILE}"* ]]
  stopped_before_the_cluster
}

@test "clean-up-namespaced removes nothing when the policy file is not text at all" {
  live Service v1 stray
  printf '\0\0\1\2enabled' > "${POLICY_FILE}"
  run clean-up-namespaced
  [[ "$output" == *"Could not read the clean up policy, so nothing is removed"* ]]
  stopped_before_the_cluster
}

@test "clean-up-namespaced removes nothing for any policy value but exactly enabled" {
  live Service v1 stray
  local value
  for value in everything Enabled ENABLED true yes on 1 '"enabled "' '" enabled"' enabledd '"enabled\n"' '[enabled]' '{is: enabled}'; do
    rm -rf "${WORKING}" "${SENT}" "${K_LOG}"
    printf 'spec:\n  main:\n    environment:\n      cleanUp:\n        policy: %s\n' "${value}" > "${POLICY_FILE}"
    run clean-up-namespaced
    [[ "$output" == *"Clean up policy is neither dryrun nor enabled, so nothing is removed"* ]]
    stopped_before_the_cluster
  done
}

@test "clean-up-namespaced removes nothing when the policy is a list of documents, even if one says enabled" {
  live Service v1 stray
  printf 'spec:\n  main:\n    environment:\n      cleanUp:\n        policy: dryrun\n---\nspec:\n  main:\n    environment:\n      cleanUp:\n        policy: enabled\n' > "${POLICY_FILE}"
  run clean-up-namespaced
  [ "$status" -eq 42 ]
  run grep -- "^delete " "${K_LOG}"
  [ "$status" -ne 0 ]
}

@test "clean-up-namespaced refuses to go on with nothing declared, when everything would be a candidate" {
  : > "${CLEANUP}/declared-namespaced"
  policy enabled
  live Service v1 api
  run clean-up-namespaced
  [ "$status" -eq 48 ]
  [[ "$output" == *"Nothing namespaced is declared, so everything in the namespace would be a candidate"* ]]
  [ ! -e "${K_LOG}" ]
}

@test "clean-up-namespaced fails, and removes nothing, when it cannot read the namespace" {
  policy enabled
  live Service v1 stray
  touch "${CLUSTER}/namespace-fails"
  run clean-up-namespaced
  [ "$status" -eq 57 ]
  [[ "$output" == *"Could not read what is in the namespace"* ]]
  run grep -- "^delete " "${K_LOG}"
  [ "$status" -eq 1 ]
}
