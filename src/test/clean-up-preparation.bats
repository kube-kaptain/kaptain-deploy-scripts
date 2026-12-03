#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for clean-up-preparation: what the cluster serves, which of it clean up
# may look at and what is declared, each written to a file in work/cleanup for
# the steps that come after.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl" "${TEST_RUN_BASE}/work/manifests"
  export ENVIRONMENT="run-omg"
  export ENVIRONMENT_TYPE="env"
  MANIFESTS="${TEST_RUN_BASE}/work/manifests"
  CLEANUP="${TEST_RUN_BASE}/work/cleanup"
  CLUSTER="${TEST_RUN_BASE}/work/mock-k-cluster"
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  # A sleep that takes no time, and writes down how long it was asked for
  SLEEPS="${TEST_RUN_BASE}/work/sleeps.log"
  cat > "${TEST_MOCK_BIN}/sleep" << 'MOCK'
#!/usr/bin/env bash
echo "$1" >> "${RUN_BASE_PATH}/work/sleeps.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/sleep"
  # Something is always declared: with nothing, the script refuses
  declared apps/v1 Deployment api api/deployment.yaml
}

teardown() {
  teardown_test_dirs
}

# A manifest in the complete tree: its apiVersion, kind, name and file
declared() {
  mkdir -p "$(dirname "${MANIFESTS}/$4")"
  printf 'apiVersion: %s\nkind: %s\nmetadata:\n  name: %s\n' "$1" "$2" "$3" > "${MANIFESTS}/$4"
}

# What the cluster serves

@test "clean-up-preparation writes every kind the cluster serves with its API group, resource name, scope and whether it can be listed and deleted" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qxF "ConfigMap||configmaps|namespaced|true" "${CLEANUP}/all-api-kinds"
  grep -qxF "Deployment|apps|deployments.apps|namespaced|true" "${CLEANUP}/all-api-kinds"
  grep -qxF "ClusterRole|rbac.authorization.k8s.io|clusterroles.rbac.authorization.k8s.io|cluster|true" "${CLEANUP}/all-api-kinds"
  grep -qxF "Namespace||namespaces|cluster|true" "${CLEANUP}/all-api-kinds"
  grep -qxF "TokenReview|authentication.k8s.io|tokenreviews.authentication.k8s.io|cluster|false" "${CLEANUP}/all-api-kinds"
  [ "$(wc -l < "${CLEANUP}/all-api-kinds")" -eq 27 ]
  [ "$(LC_ALL=C sort "${CLEANUP}/all-api-kinds")" = "$(<"${CLEANUP}/all-api-kinds")" ]
}

@test "clean-up-preparation reads a kind with no short names as well as one with several" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qxF "Secret||secrets|namespaced|true" "${CLEANUP}/all-api-kinds"
  grep -qxF "CustomResourceDefinition|apiextensions.k8s.io|customresourcedefinitions.apiextensions.k8s.io|cluster|true" "${CLEANUP}/all-api-kinds"
}

@test "clean-up-preparation keeps two kinds of the same name in different API groups apart" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qxF "Event||events|namespaced|true" "${CLEANUP}/all-api-kinds"
  grep -qxF "Event|events.k8s.io|events.events.k8s.io|namespaced|true" "${CLEANUP}/all-api-kinds"
}

@test "clean-up-preparation keeps what the cluster answered as it came" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  cmp -s "${CLEANUP}/api-resources.raw" "${CLUSTER}/api-resources"
  cmp -s "${CLEANUP}/api-resources-deletable.raw" "${CLUSTER}/api-resources-deletable"
}

# What clean up may look at

@test "clean-up-preparation leaves the namespaced kinds clean up may look at" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(cut -d'|' -f1,2 "${CLEANUP}/eligible-namespaced")" = "CronJob|batch
DaemonSet|apps
Deployment|apps
Ingress|networking.k8s.io
PersistentVolumeClaim|
Pod|
ReplicaSet|apps
RoleBinding|rbac.authorization.k8s.io
Role|rbac.authorization.k8s.io
ServiceAccount|
Service|
StatefulSet|apps" ]
}

@test "clean-up-preparation leaves the cluster-scoped kinds clean up may look at" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(cut -d'|' -f1,2 "${CLEANUP}/eligible-cluster-scoped")" = "ClusterRoleBinding|rbac.authorization.k8s.io
ClusterRole|rbac.authorization.k8s.io
Node|
PersistentVolume|" ]
}

@test "clean-up-preparation says why each kind it took out was taken out" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(cut -d'|' -f1,2,6,7 "${CLEANUP}/excluded-kinds")" = "ConfigMap||accumulates, with retention rules of its own in the clean up policy of all environments and run-platforms|built in
CustomResourceDefinition|apiextensions.k8s.io|removing it removes every resource of its kind, overseen separately by the run-platform, to be controlled by its clean up policy|built in
EndpointSlice|discovery.k8s.io|only ever generated|default.txt
Endpoints||only ever generated|default.txt
Event|events.k8s.io|only ever generated|default.txt
Event||only ever generated|default.txt
Job|batch|accumulates, with retention rules of its own in the clean up policy of all environments and run-platforms|built in
Lease|coordination.k8s.io|only ever generated|default.txt
Namespace||removing it removes everything inside it, overseen separately by the run-platform, controlled by its clean up policy|built in
Secret||accumulates, with retention rules of its own in the clean up policy of all environments and run-platforms|built in
TokenReview|authentication.k8s.io|cannot be listed and deleted|the cluster" ]
}

# A dir of exclusion files of the test's own: what ships, and one more file
with_more_exclusions() {
  export CLEAN_UP_EXCLUDED_KINDS_DIR="${TEST_RUN_BASE}/excluded-kinds"
  mkdir -p "${CLEAN_UP_EXCLUDED_KINDS_DIR}"
  cp "${SCRIPTS_DIR}/data/clean-up-excluded-kinds/default.txt" "${CLEAN_UP_EXCLUDED_KINDS_DIR}/"
  printf '%s\n' "$@" > "${CLEAN_UP_EXCLUDED_KINDS_DIR}/ours.txt"
}

@test "clean-up-preparation excludes a kind another file in the dir names, and says which file" {
  also_serves certificates cert-manager.io/v1 true Certificate
  with_more_exclusions "# ours" "" "Certificate|cert-manager.io|managed by cert-manager"
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qxF "Certificate|cert-manager.io|certificates.cert-manager.io|namespaced|true|managed by cert-manager|ours.txt" "${CLEANUP}/excluded-kinds"
  run grep -F "Certificate" "${CLEANUP}/eligible-namespaced"
  [ "$status" -eq 1 ]
  grep -qF "Event||events|namespaced|true|only ever generated|default.txt" "${CLEANUP}/excluded-kinds"
}

@test "clean-up-preparation excludes every kind of an API group named by a glob, and of no other group" {
  also_serves certificates cert-manager.io/v1 true Certificate
  also_serves clusterissuers cert-manager.io/v1 false ClusterIssuer
  also_serves orders acme.cert-manager.io/v1 true Order
  also_serves widgets example.org/v1 true Widget
  with_more_exclusions "*|*cert-manager.io|managed by cert-manager"
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qF "Certificate|cert-manager.io|certificates.cert-manager.io|namespaced|true|managed by cert-manager|ours.txt" "${CLEANUP}/excluded-kinds"
  grep -qF "ClusterIssuer|cert-manager.io|clusterissuers.cert-manager.io|cluster|true|managed by cert-manager|ours.txt" "${CLEANUP}/excluded-kinds"
  grep -qF "Order|acme.cert-manager.io|orders.acme.cert-manager.io|namespaced|true|managed by cert-manager|ours.txt" "${CLEANUP}/excluded-kinds"
  grep -qxF "Widget|example.org|widgets.example.org|namespaced|true" "${CLEANUP}/eligible-namespaced"
}

@test "clean-up-preparation excludes CustomResourceDefinitions on a run-platform as on an environment" {
  export ENVIRONMENT_TYPE="meta-env"
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qF "CustomResourceDefinition|apiextensions.k8s.io|customresourcedefinitions.apiextensions.k8s.io|cluster|true|removing it removes every resource of its kind, overseen separately by the run-platform, to be controlled by its clean up policy|built in" "${CLEANUP}/excluded-kinds"
  run grep -F "CustomResourceDefinition" "${CLEANUP}/eligible-cluster-scoped"
  [ "$status" -eq 1 ]
}

@test "clean-up-preparation fails when there is no file of excluded kinds to go by" {
  export CLEAN_UP_EXCLUDED_KINDS_DIR="${TEST_RUN_BASE}/nothing-here"
  mkdir -p "${CLEAN_UP_EXCLUDED_KINDS_DIR}"
  run clean-up-preparation
  [ "$status" -eq 42 ]
  [[ "$output" == *"No file of kinds clean up never looks at"* ]]
  [ ! -e "${K_LOG}" ]
}

@test "clean-up-preparation puts every kind served in exactly one of excluded, eligible namespaced and eligible cluster-scoped" {
  also_serves widgets example.org/v1 true Widget
  ALSO_SERVED_DELETABLE=false also_serves gadgets example.org/v1 false Gadget
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qxF "Widget|example.org|widgets.example.org|namespaced|true" "${CLEANUP}/eligible-namespaced"
  grep -qxF "Gadget|example.org|gadgets.example.org|cluster|false|cannot be listed and deleted|the cluster" "${CLEANUP}/excluded-kinds"
  local served placed
  served=$(wc -l < "${CLEANUP}/all-api-kinds")
  placed=$(cat "${CLEANUP}/excluded-kinds" "${CLEANUP}/eligible-namespaced" "${CLEANUP}/eligible-cluster-scoped" | cut -d'|' -f1-5 | LC_ALL=C sort -u | wc -l)
  [ "${served}" -eq 29 ]
  [ "${placed}" -eq 29 ]
}

# What is declared

@test "clean-up-preparation lists every manifest with its kind, API group, name and file, sorted" {
  declared v1 Service api api/service.yaml
  declared v1 ConfigMap api-config api/configmap.yaml
  declared rbac.authorization.k8s.io/v1 ClusterRole run-omg-reader rbac/clusterrole.yaml
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(<"${CLEANUP}/declared")" = "ClusterRole|rbac.authorization.k8s.io|run-omg-reader|rbac/clusterrole.yaml
ConfigMap||api-config|api/configmap.yaml
Deployment|apps|api|api/deployment.yaml
Service||api|api/service.yaml" ]
}

@test "clean-up-preparation splits what is declared by whether the cluster says its kind is namespaced" {
  declared v1 Service api api/service.yaml
  declared v1 ConfigMap api-config api/configmap.yaml
  declared v1 Namespace run-omg namespace.yaml
  declared rbac.authorization.k8s.io/v1 ClusterRole run-omg-reader rbac/clusterrole.yaml
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(<"${CLEANUP}/declared-namespaced")" = "ConfigMap||api-config|api/configmap.yaml
Deployment|apps|api|api/deployment.yaml
Service||api|api/service.yaml" ]
  [ "$(<"${CLEANUP}/declared-cluster-scoped")" = "ClusterRole|rbac.authorization.k8s.io|run-omg-reader|rbac/clusterrole.yaml
Namespace||run-omg|namespace.yaml" ]
}

@test "clean-up-preparation handles a declared custom kind the cluster serves" {
  also_serves widgets example.org/v1 true Widget
  declared example.org/v1 Widget one widgets/widget-one.yaml
  run clean-up-preparation
  [ "$status" -eq 0 ]
  grep -qxF "Widget|example.org|one|widgets/widget-one.yaml" "${CLEANUP}/declared-namespaced"
}

@test "clean-up-preparation fails on a declared kind the cluster does not serve, naming every one" {
  declared example.org/v1 Widget one widgets/widget-one.yaml
  declared example.org/v1 Gadget two gadgets/gadget-two.yaml
  run clean-up-preparation
  [ "$status" -eq 50 ]
  [[ "$output" == *"Declared kinds this cluster does not serve: 2"* ]]
  [[ "$output" == *"  - widgets/widget-one.yaml: Widget in example.org"* ]]
  [[ "$output" == *"  - gadgets/gadget-two.yaml: Gadget in example.org"* ]]
}

@test "clean-up-preparation does not take a kind for one of the same name in another API group" {
  declared example.org/v1 Deployment imposter deployment-imposter.yaml
  run clean-up-preparation
  [ "$status" -eq 50 ]
  [[ "$output" == *"  - deployment-imposter.yaml: Deployment in example.org"* ]]
}

# The whole

@test "clean-up-preparation asks the cluster only which kinds it serves, and changes nothing" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(<"${K_LOG}")" = "api-resources --no-headers
api-resources --verbs=list,delete -o name" ]
}

@test "clean-up-preparation says what it found in the log, and nothing in chat" {
  declared v1 Namespace run-omg namespace.yaml
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ ! -e "${TEST_RUN_BASE}/work/notifications.log" ]
  grep -qF "Clean up prepared: 27 kinds served, of which 12 namespaced and 4 cluster-scoped are eligible; 1 namespaced and 1 cluster-scoped resources declared" "${TEST_RUN_BASE}/work/container.log"
}

@test "clean-up-preparation fails when the cluster cannot be asked which kinds it serves, having tried 4 times 5 seconds apart" {
  touch "${CLUSTER}/api-resources-fails"
  run clean-up-preparation
  [ "$status" -eq 57 ]
  grep -qxF "ERROR: Could not ask the cluster which kinds it serves, tried 4 times - inspect ${CLEANUP}/api-resources.err" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$(<"${K_LOG}")" = "api-resources --no-headers
api-resources --no-headers
api-resources --no-headers
api-resources --no-headers" ]
  [ "$(<"${SLEEPS}")" = "5
5
5" ]
  grep -qxF "LOG: Asking the cluster which kinds it serves failed, trying again in 5 seconds (try 1 of 4)" "${TEST_RUN_BASE}/work/container.log"
  grep -qxF "LOG: Asking the cluster which kinds it serves failed, trying again in 5 seconds (try 3 of 4)" "${TEST_RUN_BASE}/work/container.log"
}

@test "clean-up-preparation keeps what the cluster said each time it could not be asked" {
  touch "${CLUSTER}/api-resources-fails"
  run clean-up-preparation
  [ "$status" -eq 57 ]
  [ "$(<"${CLEANUP}/api-resources.err")" = "Try 1 of 4, asking the cluster which kinds it serves:
error: unable to retrieve the complete list of server APIs
Try 2 of 4, asking the cluster which kinds it serves:
error: unable to retrieve the complete list of server APIs
Try 3 of 4, asking the cluster which kinds it serves:
error: unable to retrieve the complete list of server APIs
Try 4 of 4, asking the cluster which kinds it serves:
error: unable to retrieve the complete list of server APIs" ]
}

@test "clean-up-preparation tries again when the cluster cannot be asked, carries on once it can, and says in chat that it took retries" {
  echo 2 > "${CLUSTER}/api-resources-fails"
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(<"${K_LOG}")" = "api-resources --no-headers
api-resources --no-headers
api-resources --no-headers
api-resources --verbs=list,delete -o name" ]
  [ "$(<"${SLEEPS}")" = "5
5" ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "INFO: Retries required to get API response: asking the cluster which kinds it serves took 3 tries - inspect ${CLEANUP}/api-resources.err" ]
  # What it then lays out is what it would have without the retries
  grep -qxF "Deployment|apps|deployments.apps|namespaced|true" "${CLEANUP}/all-api-kinds"
  grep -qF "error: unable to retrieve the complete list of server APIs" "${CLEANUP}/api-resources.err"
}

@test "clean-up-preparation tries as many times, as far apart, as it is told to" {
  touch "${CLUSTER}/api-resources-fails"
  export CLEAN_UP_API_TRIES=2
  export CLEAN_UP_API_RETRY_PAUSE=7
  run clean-up-preparation
  [ "$status" -eq 57 ]
  grep -qxF "ERROR: Could not ask the cluster which kinds it serves, tried 2 times - inspect ${CLEANUP}/api-resources.err" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$(<"${K_LOG}")" = "api-resources --no-headers
api-resources --no-headers" ]
  [ "$(<"${SLEEPS}")" = "7" ]
}

# A cluster that answers the first question, and the second only from the ask
# given on: never, if none is
second_question_fails_until() {
  local answers_from="${1:-0}"
  cat > "${TEST_MOCK_BIN}/k" << MOCK
#!/usr/bin/env bash
echo "\$*" >> "\${RUN_BASE_PATH}/work/k-commands.log"
if [[ "\$*" != *"-o name"* ]]; then
  cat "\${RUN_BASE_PATH}/work/mock-k-cluster/api-resources"
  exit 0
fi
echo "asked" >> "\${RUN_BASE_PATH}/work/second-question-asks"
if [[ ${answers_from} -gt 0 && \$(wc -l < "\${RUN_BASE_PATH}/work/second-question-asks") -ge ${answers_from} ]]; then
  cat "\${RUN_BASE_PATH}/work/mock-k-cluster/api-resources-deletable"
  exit 0
fi
echo "error: the server is currently unable to handle the request" >&2
exit 1
MOCK
  chmod +x "${TEST_MOCK_BIN}/k"
}

@test "clean-up-preparation tries the second question again too, and says that one took retries" {
  second_question_fails_until 2
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ "$(<"${K_LOG}")" = "api-resources --no-headers
api-resources --verbs=list,delete -o name
api-resources --verbs=list,delete -o name" ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "INFO: Retries required to get API response: asking the cluster which kinds can be listed and deleted took 2 tries - inspect ${CLEANUP}/api-resources.err" ]
  grep -qxF "Deployment|apps|deployments.apps|namespaced|true" "${CLEANUP}/all-api-kinds"
}

@test "clean-up-preparation fails when the cluster cannot be asked which kinds can be listed and deleted" {
  second_question_fails_until
  run clean-up-preparation
  [ "$status" -eq 57 ]
  grep -qxF "ERROR: Could not ask the cluster which kinds can be listed and deleted, tried 4 times - inspect ${CLEANUP}/api-resources.err" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qxF "Try 4 of 4, asking the cluster which kinds can be listed and deleted:" "${CLEANUP}/api-resources.err"
}

@test "clean-up-preparation keeps no record of failed asks when there were none" {
  run clean-up-preparation
  [ "$status" -eq 0 ]
  [ ! -e "${CLEANUP}/api-resources.err" ]
  [ ! -e "${SLEEPS}" ]
}

@test "clean-up-preparation fails when there are no manifests" {
  rm -rf "${MANIFESTS:?}"/*
  run clean-up-preparation
  [ "$status" -eq 48 ]
  [[ "$output" == *"No manifest files found to prepare a clean up for"* ]]
  [ ! -e "${K_LOG}" ]
}
