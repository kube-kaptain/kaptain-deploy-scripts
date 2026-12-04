#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  install_mock_interruptible_sleep
  install_mock_validate_container
  install_mock_scan_images
  install_mock_notify_images_changed
  install_mock_monitor_environment
  install_mock_clean_up
  install_mock_record_deploy_state
  install_mock_claim_deploy
  copy_fixture_manifests
  copy_fixture_templates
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

@test "deploy completes successfully with valid fixtures" {
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Starting"* ]]
  [[ "$output" == *"Deployment complete"* ]]
}

@test "deploy copies manifests to work directory" {
  deploy
  [ -f "${TEST_RUN_BASE}/work/manifests/configmap.yaml" ]
  [ -f "${TEST_RUN_BASE}/work/manifests/deployment.yaml" ]
}

@test "deploy decrypts secrets to work directory" {
  deploy
  [ -f "${TEST_RUN_BASE}/work/decrypted/DbPassword" ]
  [ -f "${TEST_RUN_BASE}/work/decrypted/ApiKey" ]
}

@test "deploy decrypts secrets with correct values" {
  deploy
  db_pass=$(<"${TEST_RUN_BASE}/work/decrypted/DbPassword")
  api_key=$(<"${TEST_RUN_BASE}/work/decrypted/ApiKey")
  [ "${db_pass}" = "super-secret-db-pass-123" ]
  [ "${api_key}" = "sk-test-key-abc-456" ]
}

@test "deploy processes templates into yaml" {
  deploy
  [ -f "${TEST_RUN_BASE}/work/manifests/secret.yaml" ]
  [ ! -f "${TEST_RUN_BASE}/work/manifests/secret.template.yaml" ]
}

@test "deploy substitutes secrets into templates" {
  deploy
  result=$(<"${TEST_RUN_BASE}/work/manifests/secret.yaml")
  [[ "${result}" == *"super-secret-db-pass-123"* ]]
  [[ "${result}" == *"sk-test-key-abc-456"* ]]
}

@test "deploy names a Secret the build left marked for its checksum, and what refers to it, before the tree is split" {
  yq -i '.metadata.name = "my-app-secret-checksum"' "${TEST_RUN_BASE}/manifests/secret.template.yaml"
  yq -i '.spec.template.spec.containers[0].envFrom[0].secretRef.name = "my-app-secret-checksum"' "${TEST_RUN_BASE}/manifests/deployment.yaml"

  run deploy
  [ "$status" -eq 0 ]
  local named
  named=$(yq '.metadata.name' "${TEST_RUN_BASE}/work/stages/deploy/secret.yaml")
  [[ "${named}" =~ ^my-app-[a-z2-7]{5}$ ]]
  [ "$(yq '.spec.template.spec.containers[0].envFrom[0].secretRef.name' "${TEST_RUN_BASE}/work/stages/deploy/deployment.yaml")" = "${named}" ]
}

@test "deploy copies an environment's whole tree to the deploy stage and applies from there" {
  run deploy
  [ "$status" -eq 0 ]
  [ -f "${TEST_RUN_BASE}/work/manifests/configmap.yaml" ]
  cmp "${TEST_RUN_BASE}/work/manifests/configmap.yaml" "${TEST_RUN_BASE}/work/stages/deploy/configmap.yaml"
  cmp "${TEST_RUN_BASE}/work/manifests/secret.yaml" "${TEST_RUN_BASE}/work/stages/deploy/secret.yaml"
  grep -q -- "apply --server-side --field-manager=kaptain/env/run-test-env -R -f ${TEST_RUN_BASE}/work/stages/deploy/" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "deploy validates the complete tree, never the dirs split out of it" {
  run deploy
  [ "$status" -eq 0 ]
  grep -q -- "--dry-run=server .* -f ${TEST_RUN_BASE}/work/manifests/configmap.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
  run grep -- "--dry-run=server .* -f ${TEST_RUN_BASE}/work/stages/" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "deploy splits a run-platform's own set and a seed-and-compare set, secrets assembled, out of a tree that stays complete and applies the rest" {
  export ENVIRONMENT="run-platform-test"
  export ENVIRONMENT_TYPE="meta-env"
  mkdir -p "${TEST_RUN_BASE}/manifests/run-platform-test"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: run-platform-own\n' \
    > "${TEST_RUN_BASE}/manifests/run-platform-test/configmap.yaml"
  mkdir -p "${TEST_RUN_BASE}/manifests/run-env-child"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: run-env-child-run-environment-seed-and-compare-marker\n  namespace: do-not-deploy-kaptain-seed-and-compare-marker-file-only\n' \
    > "${TEST_RUN_BASE}/manifests/run-env-child/run-environment-seed-and-compare-marker.yaml"
  cp "${FIXTURES_DIR}/templates/secret.template.yaml" "${TEST_RUN_BASE}/manifests/run-env-child/"
  run deploy
  [ "$status" -eq 0 ]
  local tree="${TEST_RUN_BASE}/work/manifests"
  local seeded="${TEST_RUN_BASE}/work/seed/run-env-child"
  local staged="${TEST_RUN_BASE}/work/stages/deploy"
  # The seeded child and the run-platform's own set are copied out, assembled
  [ -f "${seeded}/secret.yaml" ]
  [[ "$(<"${seeded}/secret.yaml")" == *"super-secret-db-pass-123"* ]]
  [ -f "${TEST_RUN_BASE}/work/self/configmap.yaml" ]
  # The tree they came from is still complete, less the marker
  [ -f "${tree}/run-env-child/secret.yaml" ]
  [ -f "${tree}/run-platform-test/configmap.yaml" ]
  [ -f "${tree}/configmap.yaml" ]
  [ -z "$(find "${TEST_RUN_BASE}/work" -name 'run-environment-seed-and-compare-marker.yaml')" ]
  # Both are validated in the tree
  grep -q -- "--dry-run=server .* -f ${tree}/run-env-child/secret.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
  grep -q -- "--dry-run=server .* -f ${tree}/run-platform-test/configmap.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
  # Neither is in the stage that holds the rest
  [ -f "${staged}/configmap.yaml" ]
  [ ! -e "${staged}/run-env-child" ]
  [ ! -e "${staged}/run-platform-test" ]
}

# A run-platform's own set and its seeded children
#
# The mock k keeps a fake cluster, empty unless a test puts something in it, so
# by default a run-platform finds both its own set and its seeds missing.

# A run-platform with its own set and one seed-and-compare child, each a single
# ConfigMap, alongside the fixtures that make up the rest
run_platform_with_one_seed() {
  export ENVIRONMENT="run-platform-test"
  export ENVIRONMENT_TYPE="meta-env"
  mkdir -p "${TEST_RUN_BASE}/manifests/run-platform-test" "${TEST_RUN_BASE}/manifests/run-env-child"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: run-platform-own\n' \
    > "${TEST_RUN_BASE}/manifests/run-platform-test/configmap.yaml"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: run-env-child-config\n' \
    > "${TEST_RUN_BASE}/manifests/run-env-child/configmap.yaml"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: run-env-child-run-environment-seed-and-compare-marker\n  namespace: do-not-deploy-kaptain-seed-and-compare-marker-file-only\n' \
    > "${TEST_RUN_BASE}/manifests/run-env-child/run-environment-seed-and-compare-marker.yaml"
  SELF_SET="${TEST_RUN_BASE}/work/self"
  SEED_SET="${TEST_RUN_BASE}/work/seed/run-env-child"
  STAGED="${TEST_RUN_BASE}/work/stages/deploy"
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
}

# The run-platform's own deployer workload, mounting the named ConfigMap
write_own_workload() {
  local kind="$1"
  local file="$2"
  local config="$3"
  if [[ "${kind}" == "Deployment" ]]; then
    printf 'apiVersion: apps/v1\nkind: Deployment\nmetadata:\n  name: run-platform-test\nspec:\n  template:\n    spec:\n      volumes:\n        - name: configmap\n          configMap:\n            name: %s\n' "${config}" > "${file}"
  else
    printf 'apiVersion: batch/v1\nkind: CronJob\nmetadata:\n  name: run-platform-test\n  annotations:\n    keelson.pro/policy: patch\nspec:\n  suspend: true\n  jobTemplate:\n    spec:\n      template:\n        spec:\n          volumes:\n            - name: configmap\n              configMap:\n                name: %s\n' "${config}" > "${file}"
  fi
}

line_of() {
  grep -n -- "$1" "${K_LOG}" | head -n 1 | cut -d: -f1
}

@test "deploy on a run-platform reapplies its own set first, then the rest, then its seeds" {
  run_platform_with_one_seed
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deployment complete"* ]]
  [ "$(grep -c -- "-R -f" "${K_LOG}")" -eq 3 ]
  local own rest seed
  own=$(line_of "-R -f ${SELF_SET}")
  rest=$(line_of "-R -f ${STAGED}/")
  seed=$(line_of "-R -f ${SEED_SET}")
  [ "${own}" -lt "${rest}" ]
  [ "${rest}" -lt "${seed}" ]
}

@test "deploy on a run-platform says in chat what it is reapplying and why" {
  run_platform_with_one_seed
  run deploy
  [ "$status" -eq 0 ]
  grep -qF "INFO: Our manifests differ from our resources (configmap.yaml missing). Reapplying, which will cause a restart. This check should pass after that." "${TEST_RUN_BASE}/work/notifications.log"
  grep -qF "INFO: The run-env-child manifests differ from its resources (configmap.yaml missing). Reapplying in full - this will cause a restart of the run-env-child environment control pod." "${TEST_RUN_BASE}/work/notifications.log"
}

@test "deploy on a run-platform does not reapply its own set or a seed because their lineage data differs, and applies that with everything else" {
  run_platform_with_one_seed
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: run-platform-test-lineage-data\ndata:\n  contract.yaml: this release\n' \
    > "${TEST_RUN_BASE}/manifests/run-platform-test/kaptain-app-lineage-data.yaml"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: run-env-child-lineage-data\ndata:\n  contract.yaml: this release\n' \
    > "${TEST_RUN_BASE}/manifests/run-env-child/kaptain-app-lineage-data.yaml"
  cluster_holds "${SELF_SET}/configmap.yaml" "${TEST_RUN_BASE}/manifests/run-platform-test/configmap.yaml"
  cluster_holds "${SEED_SET}/configmap.yaml" "${TEST_RUN_BASE}/manifests/run-env-child/configmap.yaml"
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deployment complete"* ]]
  [ "$(grep -c -- "-R -f" "${K_LOG}")" -eq 1 ]
  grep -q -- "-R -f ${STAGED}/" "${K_LOG}"
  [ -f "${STAGED}/run-platform-test/kaptain-app-lineage-data.yaml" ]
  [ -f "${STAGED}/run-env-child/kaptain-app-lineage-data.yaml" ]
  [ ! -e "${SELF_SET}/kaptain-app-lineage-data.yaml" ]
  [ ! -e "${SEED_SET}/kaptain-app-lineage-data.yaml" ]
  run grep -F "differ from" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
}

@test "deploy on a run-platform leaves its own set and its seeds alone when they match the cluster" {
  run_platform_with_one_seed
  cluster_holds "${SELF_SET}/configmap.yaml" "${TEST_RUN_BASE}/manifests/run-platform-test/configmap.yaml"
  cluster_holds "${SEED_SET}/configmap.yaml" "${TEST_RUN_BASE}/manifests/run-env-child/configmap.yaml"
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deployment complete"* ]]
  [ "$(grep -c -- "-R -f" "${K_LOG}")" -eq 1 ]
  grep -q -- "-R -f ${STAGED}/" "${K_LOG}"
  run grep -F "differ from" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
}

@test "deploy on a run-platform in deployment mode stands down once it has changed its own pod template" {
  install_mock_interruptible_sleep_killer  # Killed while it waits to be replaced
  run_platform_with_one_seed
  export DEPLOY_MODE="deployment"
  write_own_workload Deployment "${TEST_RUN_BASE}/manifests/run-platform-test/deployment.yaml" run-platform-own-bbbbb
  write_own_workload Deployment "${TEST_RUN_BASE}/deployment-previous.yaml" run-platform-own-aaaaa
  cluster_holds "${SELF_SET}/deployment.yaml" "${TEST_RUN_BASE}/deployment-previous.yaml"
  run deploy
  [[ "$output" == *"Waiting up to 600 seconds to be replaced by an up-to-date pod from our reapplied manifests"* ]]
  [[ "$output" != *"Deployment complete"* ]]
  grep -q -- "-R -f ${SELF_SET}" "${K_LOG}"
  run grep -- "-R -f ${STAGED}/" "${K_LOG}"
  [ "$status" -eq 1 ]
  run grep -- "-R -f ${SEED_SET}" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy on a run-platform fails when it reapplied itself and was never replaced" {
  # The wait for a replacement returns, then the sleep for inspection kills it
  interruptible_sleep() {
    local count_file="${RUN_BASE_PATH}/work/sleep-count"
    local count=0
    if [[ -f "${count_file}" ]]; then
      count=$(<"${count_file}")
    fi
    count=$((count + 1))
    echo "${count}" > "${count_file}"
    if [[ "${count}" -ge 2 ]]; then
      kill -KILL $$ 2>/dev/null
    fi
    return 0
  }
  export -f interruptible_sleep
  run_platform_with_one_seed
  export DEPLOY_MODE="deployment"
  export SELF_REPLACEMENT_WAIT="30"
  write_own_workload Deployment "${TEST_RUN_BASE}/manifests/run-platform-test/deployment.yaml" run-platform-own-bbbbb
  write_own_workload Deployment "${TEST_RUN_BASE}/deployment-previous.yaml" run-platform-own-aaaaa
  cluster_holds "${SELF_SET}/deployment.yaml" "${TEST_RUN_BASE}/deployment-previous.yaml"
  run deploy
  [[ "$output" == *"Reapplied our own manifests 30 seconds ago and this pod has not been replaced"* ]]
  [[ "$output" == *"Deployment error during 'Waiting to be replaced'"* ]]
  [[ "$output" == *"Exit code: 60"* ]]
  [[ "$output" == *"Sleeping forever for inspection"* ]]
  run grep -- "-R -f ${STAGED}/" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy on a run-platform in job mode hands over to a new Job once it has changed its own CronJob" {
  run_platform_with_one_seed
  export HOSTNAME="run-platform-test-29384756-abcde"
  write_own_workload CronJob "${TEST_RUN_BASE}/manifests/run-platform-test/cronjob.yaml" run-platform-own-bbbbb
  write_own_workload CronJob "${TEST_RUN_BASE}/cronjob-previous.yaml" run-platform-own-aaaaa
  cluster_holds "${SELF_SET}/cronjob.yaml" "${TEST_RUN_BASE}/cronjob-previous.yaml"
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" != *"Deployment complete"* ]]
  grep -q -E -- "^create job --from=cronjob/run-platform-test run-platform-test-reapply-[0-9]+$" "${K_LOG}"
  run grep -- "-R -f ${STAGED}/" "${K_LOG}"
  [ "$status" -eq 1 ]
  run grep -- "-R -f ${SEED_SET}" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy stops, letting go of the deploy and doing nothing more, when a newer deploy of it is already on its way" {
  run_platform_with_one_seed
  cat > "${TEST_MOCK_BIN}/reapply-self-if-changed" << 'MOCK'
#!/usr/bin/env bash
echo "superseded" > "${RUN_BASE_PATH}/work/self-outcome"
MOCK
  chmod +x "${TEST_MOCK_BIN}/reapply-self-if-changed"
  run deploy
  [ "$status" -eq 0 ]
  [ "$(tail -n 2 "${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "phase|Superseded|
interrupted" ]
  [[ "$output" != *"Deployment complete"* ]]
  run grep -- "-R -f ${STAGED}/" "${K_LOG}"
  [ "$status" -eq 1 ]
  run grep -- "-R -f ${SEED_SET}" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy that hands over lets go of the deploy as it goes, so the new Job does not wait for a pod that has gone" {
  run_platform_with_one_seed
  export HOSTNAME="run-platform-test-29384756-abcde"
  write_own_workload CronJob "${TEST_RUN_BASE}/manifests/run-platform-test/cronjob.yaml" run-platform-own-bbbbb
  write_own_workload CronJob "${TEST_RUN_BASE}/cronjob-previous.yaml" run-platform-own-aaaaa
  cluster_holds "${SELF_SET}/cronjob.yaml" "${TEST_RUN_BASE}/cronjob-previous.yaml"
  run deploy
  [ "$status" -eq 0 ]
  [ "$(tail -n 2 "${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "phase|Handed over|
interrupted" ]
  run grep -E "^(finished|failed)" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  [ "$status" -eq 1 ]
}

@test "deploy on a run-platform applies nothing else when its own set cannot be reapplied" {
  run_platform_with_one_seed
  cluster_fails apply
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"Reapplying our own manifests failed"* ]]
  run grep -- "-R -f ${STAGED}/" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy on an environment compares nothing with the cluster" {
  run deploy
  [ "$status" -eq 0 ]
  run grep -- "-o yaml" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

# Namespaces first, then each child's role binding in its own namespace

@test "deploy fails an environment whose manifests hold a Namespace, before asking the cluster anything" {
  mkdir -p "${TEST_RUN_BASE}/manifests/app-one"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: app-one-space\n' \
    > "${TEST_RUN_BASE}/manifests/app-one/namespace.yaml"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"Namespaces in a env deploy: 1"* ]]
  [[ "$output" == *"app-one/namespace.yaml"* ]]
  [ ! -f "${TEST_RUN_BASE}/work/k-commands.log" ]
}

@test "deploy on an environment never runs the namespaces step" {
  cat > "${TEST_MOCK_BIN}/apply-namespaces" << 'MOCK'
#!/usr/bin/env bash
echo "apply-namespaces was called" >> "${RUN_BASE_PATH}/work/unexpected.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/apply-namespaces"
  run deploy
  [ "$status" -eq 0 ]
  [ ! -f "${TEST_RUN_BASE}/work/unexpected.log" ]
}

@test "deploy on a run-platform dry-runs and applies its Namespaces before it validates the tree" {
  run_platform_with_one_seed
  mkdir -p "${TEST_RUN_BASE}/manifests/app-one"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: app-one-space\n' \
    > "${TEST_RUN_BASE}/manifests/app-one/namespace.yaml"
  run deploy
  [ "$status" -eq 0 ]
  local staged_namespaces="${TEST_RUN_BASE}/work/stages/namespaces"
  [ -f "${staged_namespaces}/app-one/namespace.yaml" ]
  [ ! -e "${STAGED}/app-one/namespace.yaml" ]
  local namespace_dry_run namespace_apply tree_dry_run own rest
  namespace_dry_run=$(line_of "--dry-run=server .* -f ${staged_namespaces}/app-one/namespace.yaml")
  namespace_apply=$(line_of "-R -f ${staged_namespaces}")
  tree_dry_run=$(line_of "--dry-run=server .* -f ${TEST_RUN_BASE}/work/manifests/")
  own=$(line_of "-R -f ${SELF_SET}")
  rest=$(line_of "-R -f ${STAGED}/")
  [ "${namespace_dry_run}" -lt "${namespace_apply}" ]
  [ "${namespace_apply}" -lt "${tree_dry_run}" ]
  [ "${tree_dry_run}" -lt "${own}" ]
  [ "${own}" -lt "${rest}" ]
}

@test "deploy on a run-platform applies its CRDs before its Namespaces" {
  run_platform_with_one_seed
  mkdir -p "${TEST_RUN_BASE}/manifests/app-one"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: app-one-space\n' \
    > "${TEST_RUN_BASE}/manifests/app-one/namespace.yaml"
  printf 'apiVersion: apiextensions.k8s.io/v1\nkind: CustomResourceDefinition\nmetadata:\n  name: widgets.example.com\n' \
    > "${TEST_RUN_BASE}/manifests/app-one/customresourcedefinition-widget.yaml"
  run deploy
  [ "$status" -eq 0 ]
  local crd_wait namespace_dry_run
  crd_wait=$(line_of "^get customresourcedefinition ")
  namespace_dry_run=$(line_of "--dry-run=server .* -f ${TEST_RUN_BASE}/work/stages/namespaces/")
  [ "${crd_wait}" -lt "${namespace_dry_run}" ]
}

# CRDs go in before the tree is validated

write_widget_crd() {
  local file="$1"
  mkdir -p "$(dirname "${file}")"
  printf 'apiVersion: apiextensions.k8s.io/v1\nkind: CustomResourceDefinition\nmetadata:\n  name: widgets.example.com\n' > "${file}"
}

@test "deploy on a run-platform dry-runs, applies and waits on its CRDs before it validates the tree" {
  run_platform_with_one_seed
  write_widget_crd "${TEST_RUN_BASE}/manifests/app-one/customresourcedefinition-widget.yaml"
  run deploy
  [ "$status" -eq 0 ]
  local crds="${TEST_RUN_BASE}/work/stages/crds"
  [ -f "${crds}/app-one/customresourcedefinition-widget.yaml" ]
  [ ! -e "${STAGED}/app-one/customresourcedefinition-widget.yaml" ]
  local crd_dry_run crd_apply crd_wait tree_dry_run own
  crd_dry_run=$(line_of "--dry-run=server .* -f ${crds}/app-one/customresourcedefinition-widget.yaml")
  crd_apply=$(line_of "-R -f ${crds}")
  crd_wait=$(line_of "^get customresourcedefinition widgets.example.com ")
  tree_dry_run=$(line_of "--dry-run=server .* -f ${TEST_RUN_BASE}/work/manifests/")
  own=$(line_of "-R -f ${SELF_SET}")
  [ "${crd_dry_run}" -lt "${crd_apply}" ]
  [ "${crd_apply}" -lt "${crd_wait}" ]
  [ "${crd_wait}" -lt "${tree_dry_run}" ]
  [ "${tree_dry_run}" -lt "${own}" ]
}

@test "deploy on a run-platform still validates its CRDs with the rest of the tree" {
  run_platform_with_one_seed
  write_widget_crd "${TEST_RUN_BASE}/manifests/app-one/customresourcedefinition-widget.yaml"
  run deploy
  [ "$status" -eq 0 ]
  grep -q -- "--dry-run=server .* -f ${TEST_RUN_BASE}/work/manifests/app-one/customresourcedefinition-widget.yaml" "${K_LOG}"
}

@test "deploy on a run-platform applies nothing and validates nothing else when a CRD is refused" {
  run_platform_with_one_seed
  install_mock_k_failing_dry_run
  write_widget_crd "${TEST_RUN_BASE}/manifests/app-one/customresourcedefinition-widget.yaml"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"CRDs refused by the cluster: 1/1, none applied"* ]]
  run grep -- "-R -f" "${K_LOG}"
  [ "$status" -eq 1 ]
  run grep -- "-f ${TEST_RUN_BASE}/work/manifests/" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy fails an environment whose manifests hold a CRD, before asking the cluster anything" {
  write_widget_crd "${TEST_RUN_BASE}/manifests/app-one/customresourcedefinition-widget.yaml"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"CRDs in a env deploy: 1"* ]]
  [[ "$output" == *"app-one/customresourcedefinition-widget.yaml"* ]]
  [ ! -f "${TEST_RUN_BASE}/work/k-commands.log" ]
}

@test "deploy on an environment never runs the CRD step" {
  cat > "${TEST_MOCK_BIN}/apply-crds" << 'MOCK'
#!/usr/bin/env bash
echo "apply-crds was called" >> "${RUN_BASE_PATH}/work/unexpected.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/apply-crds"
  run deploy
  [ "$status" -eq 0 ]
  [ ! -f "${TEST_RUN_BASE}/work/unexpected.log" ]
}

# A run-platform whose one seeded child is namespace-only: it brings its own
# Namespace and a role binding in it
run_platform_with_a_namespace_only_seed() {
  run_platform_with_one_seed
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: run-env-child\n' \
    > "${TEST_RUN_BASE}/manifests/run-env-child/namespace.yaml"
  printf 'apiVersion: rbac.authorization.k8s.io/v1\nkind: RoleBinding\nmetadata:\n  name: run-env-child\n  namespace: run-env-child\n' \
    > "${TEST_RUN_BASE}/manifests/run-env-child/rolebinding.yaml"
  ORDER="${TEST_RUN_BASE}/work/role-binding-order.log"
  BINDING="${TEST_RUN_BASE}/work/child-role-binding/run-env-child/rolebinding.yaml"
}

@test "deploy on a run-platform applies a child's Namespace, then its role binding, then the rest, then its seed" {
  run_platform_with_a_namespace_only_seed
  install_child_role_binding_script run-env-child
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deployment complete"* ]]
  grep -qxF "k-run-env-child-role-binding-only ${BINDING}" "${TEST_RUN_BASE}/work/role-binding-commands.log"
  # How many calls k had taken when the binding went in
  local namespaces binding_after rest seed
  namespaces=$(line_of "-R -f ${TEST_RUN_BASE}/work/stages/namespaces")
  binding_after=$(grep -v -- "--dry-run" "${ORDER}" | cut -d' ' -f1)
  rest=$(line_of "-R -f ${STAGED}/")
  seed=$(line_of "-R -f ${SEED_SET}")
  [ "${namespaces}" -lt "${binding_after}" ]
  [ "${binding_after}" -lt "${rest}" ]
  [ "${rest}" -lt "${seed}" ]
}

@test "deploy on a run-platform never sends a child's own-namespace role binding through k" {
  run_platform_with_a_namespace_only_seed
  install_child_role_binding_script run-env-child
  run deploy
  [ "$status" -eq 0 ]
  [ -f "${BINDING}" ]
  [ ! -e "${SEED_SET}/rolebinding.yaml" ]
  [ ! -e "${TEST_RUN_BASE}/work/manifests/run-env-child/rolebinding.yaml" ]
  run grep -- "rolebinding.yaml" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy on a run-platform dry-runs that role binding through the child's script once its Namespace is in, before its own set or anything else" {
  run_platform_with_a_namespace_only_seed
  install_child_role_binding_script run-env-child
  run deploy
  [ "$status" -eq 0 ]
  [ "$(head -n 1 "${TEST_RUN_BASE}/work/role-binding-commands.log")" = "k-run-env-child-role-binding-only --dry-run ${BINDING}" ]
  local namespaces dry_run_after own
  namespaces=$(line_of "-R -f ${TEST_RUN_BASE}/work/stages/namespaces")
  dry_run_after=$(head -n 1 "${ORDER}" | cut -d' ' -f1)
  own=$(line_of "-R -f ${SELF_SET}")
  [ "${namespaces}" -le "${dry_run_after}" ]
  [ "${dry_run_after}" -lt "${own}" ]
}

@test "deploy on a run-platform applies nothing past its Namespaces when a child's role binding script is not in the image" {
  run_platform_with_a_namespace_only_seed
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"k-run-env-child-role-binding-only is not in this image"* ]]
  [ "$(grep -c -- "-R -f" "${K_LOG}")" -eq 1 ]
  grep -q -- "-R -f ${TEST_RUN_BASE}/work/stages/namespaces" "${K_LOG}"
}

@test "deploy on a run-platform applies nothing past its Namespaces when a child's role binding is refused" {
  run_platform_with_a_namespace_only_seed
  install_child_role_binding_script run-env-child
  child_role_binding_script_refuses run-env-child
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"The run-env-child role binding was refused"* ]]
  [ "$(grep -c -- "-R -f" "${K_LOG}")" -eq 1 ]
  grep -q -- "-R -f ${TEST_RUN_BASE}/work/stages/namespaces" "${K_LOG}"
}

@test "deploy fails an environment whose manifests hold a seed-and-compare marker" {
  mkdir -p "${TEST_RUN_BASE}/manifests/run-env-child"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: stray-marker\n  namespace: do-not-deploy-kaptain-seed-and-compare-marker-file-only\n' \
    > "${TEST_RUN_BASE}/manifests/run-env-child/run-environment-seed-and-compare-marker.yaml"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"Seed-and-compare marker in a env deploy"* ]]
  ! grep -q 'apply --server-side' "${TEST_RUN_BASE}/work/k-commands.log" 2>/dev/null
}

@test "deploy calls k apply --dry-run=server --server-side for validation" {
  deploy
  [ -f "${TEST_RUN_BASE}/work/k-commands.log" ]
  grep -q "apply --dry-run=server --server-side --field-manager=kaptain/env/run-test-env -f" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "deploy calls k apply --server-side -R -f for actual apply" {
  deploy
  grep -q "apply --server-side --field-manager=kaptain/env/run-test-env -R -f" "${TEST_RUN_BASE}/work/k-commands.log"
  # Should have both dry-run and real apply
  local count
  count=$(grep -c "apply" "${TEST_RUN_BASE}/work/k-commands.log")
  [ "${count}" -ge 2 ]
}

@test "deploy creates audit directory with logs" {
  deploy
  [ -d "${TEST_RUN_BASE}/work/audit" ]
  [ -d "${TEST_RUN_BASE}/work/audit/validation" ]
  [ -f "${TEST_RUN_BASE}/work/audit/apply.log" ]
}

@test "deploy logs environment name" {
  run deploy
  [[ "$output" == *"run-test-env"* ]]
}

@test "deploy logs version" {
  run deploy
  [[ "$output" == *"v1.0.0"* ]]
}

@test "deploy fails validation if manifests source dir missing" {
  rm -rf "${TEST_RUN_BASE}/manifests"
  run deploy
  [ "$status" -eq 44 ]
  [[ "$output" == *"Manifests directory not found"* ]]
}

@test "deploy succeeds with no secrets" {
  rm -rf "${TEST_RUN_BASE}/secrets/"*
  run deploy
  [ "$status" -eq 0 ]
}

@test "deploy succeeds with no templates" {
  # Remove template files from source manifests
  rm -f "${TEST_RUN_BASE}/manifests/"*.template.yaml
  run deploy
  [ "$status" -eq 0 ]
}

@test "deploy calls scan-images before and after" {
  deploy
  [ -f "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-sorted" ]
  [ -f "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-after-sorted" ]
}

@test "deploy records the baseline after validating and before applying anything" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  live_pod my-app-7c9d8f5b6-x2k4q app=my-app Running 2
  run deploy
  [ "$status" -eq 0 ]
  [ "$(<"${TEST_RUN_BASE}/work/baseline/all")" = "Deployment|my-app|deployment.yaml" ]
  [ "$(<"${TEST_RUN_BASE}/work/baseline/restart-counts")" = "my-app-7c9d8f5b6-x2k4q|2" ]
  local validated recorded applied
  validated=$(line_of "--dry-run=server")
  recorded=$(line_of "get pods -o json")
  applied=$(line_of "-R -f ${TEST_RUN_BASE}/work/stages/deploy")
  [ "${validated}" -lt "${recorded}" ]
  [ "${recorded}" -lt "${applied}" ]
}

@test "deploy on a run-platform records the baseline before it reapplies its own set" {
  run_platform_with_one_seed
  run deploy
  [ "$status" -eq 0 ]
  [ -f "${TEST_RUN_BASE}/work/baseline/restart-counts" ]
  local recorded own
  recorded=$(line_of "get pods -o json")
  own=$(line_of "-R -f ${SELF_SET}")
  [ "${recorded}" -lt "${own}" ]
}

@test "deploy fails and applies nothing when the baseline cannot be recorded" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  cluster_fails pods
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not read the pods in run-test-env to record their restart counts"* ]]
  [[ "$output" == *"error during 'Recording the baseline'"* ]]
  run grep -- "-R -f" "${K_LOG}"
  [ "$status" -eq 1 ]
}

# Prerequisite and postdeploy jobs
#
# A Job among the fixtures, named so that it runs before the deploy or after
# it. The first can be given a ConfigMap to need.
job_among_the_fixtures() {
  local file="${TEST_RUN_BASE}/manifests/$1"
  local config="${2:-}"
  printf 'apiVersion: batch/v1\nkind: Job\nmetadata:\n  name: %s\nspec:\n  template:\n    spec:\n      containers:\n        - name: main\n          image: example.org/thing:1.0.0\n' \
    "$(basename "$1" .yaml)" > "${file}"
  if [[ -n "${config}" ]]; then
    printf '          envFrom:\n            - configMapRef:\n                name: %s\n' "${config}" >> "${file}"
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: %s\n' "${config}" \
      > "${TEST_RUN_BASE}/manifests/configmap-${config}.yaml"
  fi
}

@test "deploy runs prerequisite jobs with what they need first, then the rest, then postdeploy jobs" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures prerequisite-job-migrate.yaml migrate-config
  job_among_the_fixtures postdeploy-job-announce.yaml
  job_ends "${stages}/prerequisite/prerequisite-job-migrate.yaml" Complete
  job_ends "${stages}/postdeploy/postdeploy-job-announce.yaml" Complete
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deployment complete"* ]]
  [ -f "${stages}/prerequisite/prerequisite-job-migrate.yaml" ]
  [ -f "${stages}/prerequisite/configmap-migrate-config.yaml" ]
  [ -f "${stages}/postdeploy/postdeploy-job-announce.yaml" ]
  [ -f "${stages}/deploy/deployment.yaml" ]
  [ ! -e "${stages}/deploy/prerequisite-job-migrate.yaml" ]
  [ ! -e "${stages}/deploy/configmap-migrate-config.yaml" ]
  [ ! -e "${stages}/deploy/postdeploy-job-announce.yaml" ]
  local before rest after
  before=$(line_of "-R -f ${stages}/prerequisite")
  rest=$(line_of "-R -f ${stages}/deploy")
  after=$(line_of "-R -f ${stages}/postdeploy")
  [ "${before}" -lt "${rest}" ]
  [ "${rest}" -lt "${after}" ]
  [[ "$output" == *"The prerequisite jobs have finished: 1 waited for"* ]]
  [[ "$output" == *"The postdeploy jobs have finished: 1 waited for"* ]]
}

@test "deploy does the whole of the split in one step and one phase, before anything is validated" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures prerequisite-job-migrate.yaml
  # A file named as a job that is not one: the split refuses it
  cp "${TEST_RUN_BASE}/manifests/configmap.yaml" "${TEST_RUN_BASE}/manifests/postdeploy-job-sneaky.yaml"
  run deploy
  [ "$status" -eq 51 ]
  [[ "$output" == *"Named as a postdeploy job but it is not a Job"* ]]
  [[ "$output" == *"Deployment error during 'Splitting manifests'"* ]]
  [ ! -e "${K_LOG}" ]
}

@test "deploy stops with nothing else applied when a prerequisite job fails" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures prerequisite-job-migrate.yaml
  job_ends "${stages}/prerequisite/prerequisite-job-migrate.yaml" Failed
  run deploy
  [ "$status" -eq 61 ]
  [[ "$output" == *"The prerequisite job prerequisite-job-migrate failed"* ]]
  [[ "$output" != *"Deployment complete"* ]]
  run grep -- "-R -f ${stages}/deploy" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy fails on a failed postdeploy job, with everything else already applied" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures postdeploy-job-announce.yaml
  job_ends "${stages}/postdeploy/postdeploy-job-announce.yaml" Failed
  run deploy
  [ "$status" -eq 61 ]
  [[ "$output" == *"The postdeploy job postdeploy-job-announce failed"* ]]
  [[ "$output" != *"Deployment complete"* ]]
  grep -q -- "-R -f ${stages}/deploy" "${K_LOG}"
}

@test "deploy does not wait for a job that was in the cluster before it ran" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures prerequisite-job-migrate.yaml
  cluster_holds "${TEST_RUN_BASE}/work/manifests/prerequisite-job-migrate.yaml" "${TEST_RUN_BASE}/manifests/prerequisite-job-migrate.yaml"
  job_ends "${stages}/prerequisite/prerequisite-job-migrate.yaml" Failed
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deployment complete"* ]]
  run grep -- "^get -f ${stages}/prerequisite" "${K_LOG}"
  [ "$status" -eq 1 ]
}

# The stability check

@test "deploy checks the environment is stable after everything is applied and before the postdeploy jobs" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures postdeploy-job-announce.yaml
  job_ends "${stages}/postdeploy/postdeploy-job-announce.yaml" Complete
  run deploy
  [ "$status" -eq 0 ]
  local applied checked after
  applied=$(line_of "-R -f ${stages}/deploy")
  checked=$(line_of "^monitor-environment$")
  after=$(line_of "-R -f ${stages}/postdeploy")
  [ "${applied}" -lt "${checked}" ]
  [ "${checked}" -lt "${after}" ]
}

@test "deploy runs the real stability check against what it declared and recorded" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  export MONITOR_ENVIRONMENT_SETTLE=0
  rm "${TEST_MOCK_BIN}/monitor-environment"
  mkdir -p "${TEST_RUN_BASE}/work/mock-k-cluster/snapshot/1"
  printf '{"kind":"Deployment","metadata":{"name":"my-app","generation":1},"spec":{"replicas":2},"status":{"observedGeneration":1,"updatedReplicas":2,"replicas":2,"readyReplicas":2}}' \
    > "${TEST_RUN_BASE}/work/mock-k-cluster/snapshot/1/Deployment-my-app"
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Starting stability check for 'run-test-env' with timeout of 600 seconds"* ]]
  [[ "$output" == *"Environment declared stable "*" after main deploy began!"* ]]
  [[ "$output" == *"Deployment complete"* ]]
}

@test "deploy fails, and runs no postdeploy jobs, when the environment has something that cannot get better" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  install_mock_monitor_environment 63
  job_among_the_fixtures postdeploy-job-announce.yaml
  run deploy
  [ "$status" -eq 63 ]
  [[ "$output" == *"Deployment error during 'Checking stability'"* ]]
  [[ "$output" != *"please report upstream"* ]]
  [[ "$output" != *"Deployment complete"* ]]
  run grep -- "-R -f ${TEST_RUN_BASE}/work/stages/postdeploy" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy fails when the environment is not stable in time" {
  install_mock_monitor_environment 64
  run deploy
  [ "$status" -eq 64 ]
  [[ "$output" == *"Deployment error during 'Checking stability'"* ]]
  [[ "$output" != *"please report upstream"* ]]
  [[ "$output" != *"Deployment complete"* ]]
}

# Three things told apart by the exit code: the deployment failing, our own
# side being broken, and an error nobody handled

@test "deploy calls a step that decided to fail a deployment error, and asks for no report" {
  local code
  for code in 43 64 68; do
    # A fresh work dir each time round, with the mock cluster put back in it
    rm -rf "${TEST_RUN_BASE}/work"
    mkdir -p "${TEST_RUN_BASE}/work"
    install_mock_k
    install_mock_monitor_environment "${code}"
    run deploy
    [ "$status" -eq "${code}" ]
    grep -q "^FAILURE: Deployment error during 'Checking stability'$" "${TEST_RUN_BASE}/work/notifications.log"
    [[ "$output" != *"Internal error"* ]]
    [[ "$output" != *"Unhandled error"* ]]
    [[ "$output" != *"please report upstream"* ]]
  done
}

@test "deploy calls a step that found our own side broken an internal error, and asks for it to be reported" {
  install_mock_monitor_environment 42
  run deploy
  [ "$status" -eq 42 ]
  grep -q "^FAILURE: Internal error during 'Checking stability', please report upstream\.$" "${TEST_RUN_BASE}/work/notifications.log"
  [[ "$output" != *"Deployment error"* ]]
  [[ "$output" != *"Unhandled error"* ]]
  [[ "$output" != *"Deployment complete"* ]]
}

@test "deploy calls a code none of our scripts chose an unhandled error, whichever step it comes from, and asks for it to be reported" {
  local code
  for code in 1 2 3 4 41 124 125 126 127 137; do
    # A fresh work dir each time round, with the mock cluster put back in it
    rm -rf "${TEST_RUN_BASE}/work"
    mkdir -p "${TEST_RUN_BASE}/work"
    install_mock_k
    install_mock_monitor_environment "${code}"
    run deploy
    [ "$status" -eq "${code}" ]
    grep -q "^FAILURE: Unhandled error during 'Checking stability', please report upstream\.$" "${TEST_RUN_BASE}/work/notifications.log"
    grep -q "Command: monitor-environment$" "${TEST_RUN_BASE}/work/notifications.log"
    [[ "$output" != *"Deployment error"* ]]
    [[ "$output" != *"Internal error"* ]]
    [[ "$output" != *"Deployment complete"* ]]
  done
}

@test "deploy does not single out the stability check: the same goes for an early step" {
  cat > "${TEST_MOCK_BIN}/prepare-manifests" << 'MOCK'
#!/usr/bin/env bash
exit 1
MOCK
  chmod +x "${TEST_MOCK_BIN}/prepare-manifests"
  run deploy
  [ "$status" -eq 1 ]
  grep -q "^FAILURE: Unhandled error during 'Preparing manifests', please report upstream\.$" "${TEST_RUN_BASE}/work/notifications.log"
  grep -q "Command: prepare-manifests$" "${TEST_RUN_BASE}/work/notifications.log"
}

# The step that failed is named as it was called, whatever its exit code

@test "deploy names the step that failed in what it reports, with the arguments it was given" {
  cat > "${TEST_MOCK_BIN}/apply-jobs" << 'MOCK'
#!/usr/bin/env bash
exit 61
MOCK
  chmod +x "${TEST_MOCK_BIN}/apply-jobs"
  run deploy
  [ "$status" -eq 61 ]
  grep -q "Command: apply-jobs prerequisite$" "${TEST_RUN_BASE}/work/notifications.log"
}

@test "deploy names the step that failed, not one that went before it and passed" {
  install_mock_monitor_environment 64
  run deploy
  [ "$status" -eq 64 ]
  grep -q "Command: monitor-environment$" "${TEST_RUN_BASE}/work/notifications.log"
  run grep -c "Command:" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$output" -eq 1 ]
}

@test "deploy reports a refused main apply as a deployment error with its own exit code, not as unhandled" {
  cluster_fails apply
  run deploy
  [ "$status" -eq 56 ]
  [[ "$output" == *"Apply failed for run-test-env"* ]]
  grep -q "^FAILURE: Deployment error during 'Main deploy'$" "${TEST_RUN_BASE}/work/notifications.log"
  [[ "$output" != *"please report upstream"* ]]
}

@test "deploy reports manifests the cluster rejects as a deployment error with its own exit code" {
  install_mock_k_failing_dry_run
  run deploy
  [ "$status" -eq 55 ]
  grep -q "^FAILURE: Deployment error during 'Validating manifests'$" "${TEST_RUN_BASE}/work/notifications.log"
  [[ "$output" != *"please report upstream"* ]]
}

@test "deploy calls a token style the build should have refused an internal error, whichever of the two styles it is" {
  local style
  for style in TOKEN_NAME_STYLE TOKEN_DELIMITER_STYLE; do
    # A fresh work dir each time round, with the mock cluster put back in it
    rm -rf "${TEST_RUN_BASE}/work"
    mkdir -p "${TEST_RUN_BASE}/work"
    install_mock_k
    export TOKEN_NAME_STYLE="PascalCase"
    export TOKEN_DELIMITER_STYLE="shell"
    export "${style}=no-such-style"
    run deploy
    [ "$status" -eq 42 ]
    grep -q "^ERROR: Token style validation failed - check TOKEN_NAME_STYLE and TOKEN_DELIMITER_STYLE$" "${TEST_RUN_BASE}/work/notifications.log"
    grep -q "^FAILURE: Internal error during 'Pre-validation', please report upstream\.$" "${TEST_RUN_BASE}/work/notifications.log"
    grep -q "Command: validate_token_styles" "${TEST_RUN_BASE}/work/notifications.log"
    [[ "$output" != *"Deployment complete"* ]]
  done
}

@test "deploy reports token names its validator refuses as a deployment error with its own exit code" {
  # The fixtures' secrets are named in PascalCase, which this validator refuses
  export TOKEN_NAME_STYLE="UPPER_SNAKE"
  run deploy
  [ "$status" -eq 67 ]
  grep -q "^FAILURE: Deployment error during 'Processing secrets'$" "${TEST_RUN_BASE}/work/notifications.log"
  grep -q "Command: token name validator UPPER_SNAKE" "${TEST_RUN_BASE}/work/notifications.log"
  [[ "$output" != *"please report upstream"* ]]
}

@test "deploy fails on a Pod declared by itself, as a deployment error, before anything is applied" {
  printf 'apiVersion: v1\nkind: Pod\nmetadata:\n  name: probe\nspec:\n  containers:\n    - name: main\n      image: example.org/thing:1.0.0\n' \
    > "${TEST_RUN_BASE}/manifests/pod-probe.yaml"
  run deploy
  [ "$status" -eq 51 ]
  grep -q "^ERROR: Pods declared by themselves: 1$" "${TEST_RUN_BASE}/work/notifications.log"
  grep -q "^FAILURE: Deployment error during 'Validating manifests'$" "${TEST_RUN_BASE}/work/notifications.log"
  # The cluster was never asked anything, let alone given anything
  [ ! -e "${TEST_RUN_BASE}/work/k-commands.log" ]
}

@test "deploy reports a Secret it cannot name for its checksum as a deployment error with its own exit code" {
  # Marked, and a checksum length longer than a hash is
  export RESOURCE_CHECKSUM_LENGTH=60
  yq -i '.metadata.name = "my-app-secret-checksum"' "${TEST_RUN_BASE}/manifests/secret.template.yaml"
  run deploy
  [ "$status" -eq 69 ]
  grep -q "^FAILURE: Deployment error during 'Processing secrets'$" "${TEST_RUN_BASE}/work/notifications.log"
  grep -q "Command: checksum-secrets$" "${TEST_RUN_BASE}/work/notifications.log"
  [[ "$output" != *"please report upstream"* ]]
}

# The state it records in the cluster

@test "deploy has its work dirs in place before the first thing that asks the cluster anything: the real claim reads the deploy state and takes it" {
  # The real claim-deploy, where every other test here has a stand-in. It is
  # the first step to call k, which fails if its audit dir is not there yet.
  rm "${TEST_MOCK_BIN}/claim-deploy"
  export HOSTNAME="run-test-env-this1"
  run deploy
  [ "$status" -eq 0 ]
  grep -q '^patch configmap run-test-env-deploy-state --type merge -p .*"state":"deploying".*"holder":"run-test-env-this1"' "${TEST_RUN_BASE}/work/k-commands.log"
  # What the claim logs when it cannot read, make or write it
  run grep -F "the deploy state" "${TEST_RUN_BASE}/work/container.log"
  [ "$status" -eq 1 ]
}

@test "deploy claims the deploy first, then records each phase as it begins with the lock it is in, and the end, in that order" {
  run deploy
  [ "$status" -eq 0 ]
  [ "$(<"${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "claimed|Pre-validation
phase|Preparing manifests|
phase|Processing secrets|
phase|Splitting manifests|
phase|Validating manifests|
phase|Recording the baseline|
phase|Running prerequisite jobs|Deploy
phase|Main deploy|Deploy
phase|Checking stability|
phase|Preparing for clean up|Clean up
phase|Cleaning up namespaced resources|Clean up
phase|Running postdeploy jobs|Postdeploy jobs
phase|Reporting|
finished|Complete" ]
}

@test "deploy records the end in one write: nothing is written after it" {
  run deploy
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "finished|Complete" ]
  [ "$(grep -c "^finished" "${TEST_RUN_BASE}/work/deploy-state-calls.log")" -eq 1 ]
  run grep -xF "phase|Complete|" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  [ "$status" -eq 1 ]
}

@test "deploy on a run-platform records the phases and locks only a run-platform has" {
  run_platform_with_one_seed
  cluster_holds "${SELF_SET}/configmap.yaml" "${TEST_RUN_BASE}/manifests/run-platform-test/configmap.yaml"
  run deploy
  [ "$status" -eq 0 ]
  grep -qxF "phase|Applying CRDs|Cluster foundations" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  grep -qxF "phase|Applying namespaces|Cluster foundations" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  grep -qxF "phase|Reapplying own manifests if changed|Own manifests" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  grep -qxF "phase|Applying on behalf of children|Deploy" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  grep -qxF "phase|Reapplying seeds if changed|Deploy" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
}

@test "deploy records the phase that failed and what it exited with, once, and never that it finished" {
  install_mock_monitor_environment 64
  run deploy
  [ "$status" -eq 64 ]
  [ "$(grep -c "^failed" "${TEST_RUN_BASE}/work/deploy-state-calls.log")" -eq 1 ]
  [ "$(tail -n 1 "${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "failed|Checking stability|64" ]
  run grep -E "^(finished|interrupted)" "${TEST_RUN_BASE}/work/deploy-state-calls.log"
  [ "$status" -eq 1 ]
}

@test "deploy says it has started while its own checks are still going, so one that fails is a recorded failure of 'Pre-validation'" {
  export CLEAN_UP_EXCLUDED_KINDS_DIR="${TEST_RUN_BASE}/excluded-kinds"
  mkdir -p "${CLEAN_UP_EXCLUDED_KINDS_DIR}"
  echo "Secret||ours" > "${CLEAN_UP_EXCLUDED_KINDS_DIR}/default.txt"
  run deploy
  [ "$status" -eq 53 ]
  [ "$(<"${TEST_RUN_BASE}/work/deploy-state-calls.log")" = "claimed|Pre-validation
failed|Pre-validation|53" ]
}

@test "deploy records nothing at all when it fails before the environment's name is known good" {
  cat > "${TEST_MOCK_BIN}/validate-notify" << 'MOCK'
#!/usr/bin/env bash
exit 44
MOCK
  chmod +x "${TEST_MOCK_BIN}/validate-notify"
  run deploy
  [ "$status" -eq 44 ]
  [ ! -e "${TEST_RUN_BASE}/work/deploy-state-calls.log" ]
}

@test "deploy writes its state to the cluster with the real scripts: the ConfigMap made once, and the version it finished" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  rm "${TEST_MOCK_BIN}/record-deploy-state" "${TEST_MOCK_BIN}/claim-deploy"
  run deploy
  [ "$status" -eq 0 ]
  [ "$(grep -c -- "^apply --server-side --field-manager=kaptain/env/run-test-env -R -f ${TEST_RUN_BASE}/work/deploy-state/configmap-deploy-state.yaml$" "${K_LOG}")" -eq 1 ]
  grep -qF '"state":"deploying","phase":"Pre-validation"' "${K_LOG}"
  grep -qF '"phase":"Main deploy","lock":"Deploy"' "${K_LOG}"
  grep -qF '"phase":"Checking stability","lock":null' "${K_LOG}"
  grep -qF '"state":"stable","phase":"Complete","lock":null,"holder":null,"finished-version":"v1.0.0"' "${K_LOG}"
  # Written before anything is applied, and that it finished after everything is
  local started applied finished
  started=$(line_of '"state":"deploying"')
  applied=$(line_of "-R -f ${TEST_RUN_BASE}/work/stages/deploy")
  finished=$(line_of '"state":"stable"')
  [ "${started}" -lt "${applied}" ]
  [ "${applied}" -lt "${finished}" ]
}

# Claiming the deploy, and a version that has already finished deploying

@test "deploy stands down when claim-deploy says this version has already finished: it says so, applies nothing, records nothing, and ends as a deploy does" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  install_mock_claim_deploy 2026-11-29T10:16:20Z
  run deploy
  [ "$status" -eq 0 ]
  grep -qxF "INFO: Version v1.0.0 already finished deploying at 2026-11-29T10:16:20Z - not deploying again" "${TEST_RUN_BASE}/work/notifications.log"
  [[ "$output" == *"Deployment complete - sleeping 600 seconds before exit..."* ]]
  run grep -- "-R -f" "${K_LOG}"
  [ "$status" -ne 0 ]
  [ ! -e "${TEST_RUN_BASE}/work/deploy-state-calls.log" ]
  run grep "^SUCCESS:" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
}

@test "deploy with the real claim deploys a version that has already finished again, when it has not been told otherwise" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  rm "${TEST_MOCK_BIN}/claim-deploy"
  deploy_state_holds run-test-env stable v1.0.0
  run deploy
  [ "$status" -eq 0 ]
  grep -q -- "-R -f ${TEST_RUN_BASE}/work/stages/deploy" "${K_LOG}"
  grep -q "^SUCCESS: Deployment complete for run-test-env version v1.0.0" "${TEST_RUN_BASE}/work/notifications.log"
  # It claimed, on the version of the deploy state it read, before it applied
  local claimed applied
  claimed=$(line_of '"metadata":{"resourceVersion":"7"},"data":{"version":"v1.0.0","state":"deploying","phase":"Pre-validation"')
  applied=$(line_of "-R -f ${TEST_RUN_BASE}/work/stages/deploy")
  [ "${claimed}" -lt "${applied}" ]
}

@test "deploy with the real claim, told not to redeploy, stands down on a version the deploy state says has finished" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  rm "${TEST_MOCK_BIN}/claim-deploy"
  export DEPLOY_VERSION_FINISHED_REDEPLOY="false"
  deploy_state_holds run-test-env stable v1.0.0 "" v1.0.0 2026-11-29T10:16:20Z
  run deploy
  [ "$status" -eq 0 ]
  grep -qxF "INFO: Version v1.0.0 already finished deploying at 2026-11-29T10:16:20Z - not deploying again" "${TEST_RUN_BASE}/work/notifications.log"
  run grep -E -- "-R -f|^patch " "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy with the real claim, told not to redeploy, still deploys when the last version to finish is another, or this one's last run did not end stable" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  rm "${TEST_MOCK_BIN}/claim-deploy"
  export DEPLOY_VERSION_FINISHED_REDEPLOY="false"
  local recorded
  for recorded in "stable v0.9.0" "failed v1.0.0" "interrupted v1.0.0"; do
    # A fresh work dir each time round, with the mock cluster put back in it
    rm -rf "${TEST_RUN_BASE}/work"
    mkdir -p "${TEST_RUN_BASE}/work"
    install_mock_k
    # shellcheck disable=SC2086 # Two words: the state and the version
    deploy_state_holds run-test-env ${recorded}
    run deploy
    [ "$status" -eq 0 ]
    grep -q -- "-R -f ${TEST_RUN_BASE}/work/stages/deploy" "${K_LOG}"
    grep -q "^SUCCESS: Deployment complete for run-test-env version v1.0.0" "${TEST_RUN_BASE}/work/notifications.log"
  done
}

@test "deploy refuses a value for redeploying that is neither true nor false, before it claims or does anything" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  export DEPLOY_VERSION_FINISHED_REDEPLOY="maybe"
  run deploy
  [ "$status" -eq 44 ]
  [[ "$output" == *"DEPLOY_VERSION_FINISHED_REDEPLOY must be true or false when it is set, got 'maybe'"* ]]
  run grep -E -- "^get configmap|-R -f" "${K_LOG}"
  [ "$status" -ne 0 ]
  [ ! -e "${TEST_RUN_BASE}/work/deploy-state-calls.log" ]
}

# Clean up

@test "deploy fails before it prepares or applies anything when a file of kinds clean up never looks at is wrong" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  export CLEAN_UP_EXCLUDED_KINDS_DIR="${TEST_RUN_BASE}/excluded-kinds"
  mkdir -p "${CLEAN_UP_EXCLUDED_KINDS_DIR}"
  echo "Secret||ours" > "${CLEAN_UP_EXCLUDED_KINDS_DIR}/default.txt"
  run deploy
  [ "$status" -eq 53 ]
  [[ "$output" == *"Secret is decided by clean up itself and cannot be named here"* ]]
  [[ "$output" == *"Deployment error during 'Pre-validation'"* ]]
  [ ! -e "${K_LOG}" ]
  [ ! -e "${TEST_RUN_BASE}/work/manifests/deployment.yaml" ]
}

@test "deploy cleans up once the environment is stable and before the postdeploy jobs" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures postdeploy-job-announce.yaml
  job_ends "${stages}/postdeploy/postdeploy-job-announce.yaml" Complete
  run deploy
  [ "$status" -eq 0 ]
  local checked prepared cleaned after
  checked=$(line_of "^monitor-environment$")
  prepared=$(line_of "^clean-up-preparation$")
  cleaned=$(line_of "^clean-up-namespaced$")
  after=$(line_of "-R -f ${stages}/postdeploy")
  [ "${checked}" -lt "${prepared}" ]
  [ "${prepared}" -lt "${cleaned}" ]
  [ "${cleaned}" -lt "${after}" ]
}

@test "deploy does not clean up an environment that is not stable" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  install_mock_monitor_environment 64
  run deploy
  [ "$status" -eq 64 ]
  run grep -- "^clean-up-" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy fails, and runs no postdeploy jobs, when a clean up step fails" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  install_mock_clean_up_step clean-up-namespaced 65
  job_among_the_fixtures postdeploy-job-announce.yaml
  run deploy
  [ "$status" -eq 65 ]
  [[ "$output" == *"Deployment error during 'Cleaning up namespaced resources'"* ]]
  grep -q "Command: clean-up-namespaced$" "${TEST_RUN_BASE}/work/notifications.log"
  [[ "$output" != *"Deployment complete"* ]]
  run grep -- "-R -f ${TEST_RUN_BASE}/work/stages/postdeploy" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy stops the clean up at a step that fails, naming that step's phase" {
  K_LOG="${TEST_RUN_BASE}/work/k-commands.log"
  install_mock_clean_up_step clean-up-preparation 57
  run deploy
  [ "$status" -eq 57 ]
  [[ "$output" == *"Deployment error during 'Preparing for clean up'"* ]]
  grep -q "Command: clean-up-preparation$" "${TEST_RUN_BASE}/work/notifications.log"
  run grep -- "^clean-up-namespaced$" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy reports a failed postdeploy job as failing in its own phase, not during clean up" {
  local stages="${TEST_RUN_BASE}/work/stages"
  job_among_the_fixtures postdeploy-job-announce.yaml
  job_ends "${stages}/postdeploy/postdeploy-job-announce.yaml" Failed
  run deploy
  [ "$status" -eq 61 ]
  [[ "$output" == *"Deployment error during 'Running postdeploy jobs'"* ]]
}

@test "deploy runs the real clean up against what it declared, by the policy it was built with" {
  rm "${TEST_MOCK_BIN}/clean-up-preparation" "${TEST_MOCK_BIN}/clean-up-namespaced"
  # The policy validate-container would have extracted, were it not a mock here
  mkdir -p "${TEST_RUN_BASE}/work/cleanup" "${TEST_RUN_BASE}/work/mock-k-cluster/namespace"
  printf 'apiVersion: kaptain.org/1.39\nkind: kubernetes-run-environment\nspec:\n  main:\n    environment:\n      cleanUp:\n        policy: dryrun\n' \
    > "${TEST_RUN_BASE}/work/cleanup/cleanup-policy.yaml"
  printf '{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"my-app"},"spec":{}}' \
    > "${TEST_RUN_BASE}/work/mock-k-cluster/namespace/Deployment-my-app"
  printf '{"apiVersion":"v1","kind":"Service","metadata":{"name":"left-behind"},"spec":{}}' \
    > "${TEST_RUN_BASE}/work/mock-k-cluster/namespace/Service-left-behind"
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Clean up would remove (dry run):
  Service left-behind"* ]]
  [[ "$output" != *"Deployment my-app"* ]]
  [[ "$output" == *"Deployment complete"* ]]
  grep -qxF "Deployment|apps|deployments.apps|namespaced|true" "${TEST_RUN_BASE}/work/cleanup/eligible-namespaced"
  grep -qxF "Deployment|apps|my-app|deployment.yaml" "${TEST_RUN_BASE}/work/cleanup/declared-namespaced"
}

@test "deploy outputs elapsed time" {
  run deploy
  [[ "$output" == *"seconds"* ]]
}

@test "deploy notifies start with timestamp" {
  run deploy
  [[ "$output" == *"Starting run-test-env version v1.0.0"* ]]
}

@test "deploy notifies completion" {
  run deploy
  [[ "$output" == *"Deployment complete for run-test-env"* ]]
}

@test "deploy sends completion through notify-success" {
  deploy
  grep -q "^SUCCESS: Deployment complete for run-test-env version v1.0.0" "${TEST_RUN_BASE}/work/notifications.log"
}

@test "deploy sends an error through notify-failure, not notify-error" {
  cat > "${TEST_MOCK_BIN}/apply-manifests" << 'MOCK'
#!/usr/bin/env bash
exit 56
MOCK
  chmod +x "${TEST_MOCK_BIN}/apply-manifests"
  run deploy
  [ "$status" -ne 0 ]
  grep -q "^FAILURE: Deployment error during 'Main deploy'" "${TEST_RUN_BASE}/work/notifications.log"
  ! grep -q "^ERROR: Deployment error" "${TEST_RUN_BASE}/work/notifications.log"
  ! grep -q "^SUCCESS:" "${TEST_RUN_BASE}/work/notifications.log"
}

@test "deploy stops before its first message when a notify plugin validator blocks" {
  cat > "${TEST_MOCK_BIN}/validate-notify" << 'MOCK'
#!/usr/bin/env bash
exit 44
MOCK
  chmod +x "${TEST_MOCK_BIN}/validate-notify"
  run deploy
  [ "$status" -eq 44 ]
  ! grep -q "^INFO: \*Starting" "${TEST_RUN_BASE}/work/notifications.log"
  grep -q "^FAILURE: Deployment error during 'Pre-validation'" "${TEST_RUN_BASE}/work/notifications.log"
  grep -q "Command: validate-notify" "${TEST_RUN_BASE}/work/notifications.log"
}

@test "deploy sets the chat thread key from environment and version" {
  cat > "${TEST_MOCK_BIN}/notify-info" << 'MOCK'
#!/usr/bin/env bash
echo "THREAD_KEY: ${NOTIFY_THREAD_KEY:-unset}" >> "${RUN_BASE_PATH}/work/notifications.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-info"
  deploy
  [[ "$(head -1 "${TEST_RUN_BASE}/work/notifications.log")" == "THREAD_KEY: run-test-env-v1.0.0" ]]
}

@test "deploy keeps a chat thread key it was given" {
  cat > "${TEST_MOCK_BIN}/notify-info" << 'MOCK'
#!/usr/bin/env bash
echo "THREAD_KEY: ${NOTIFY_THREAD_KEY:-unset}" >> "${RUN_BASE_PATH}/work/notifications.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-info"
  export NOTIFY_THREAD_KEY="given-key"
  deploy
  [[ "$(head -1 "${TEST_RUN_BASE}/work/notifications.log")" == "THREAD_KEY: given-key" ]]
}

# Mode-specific behavior tests

@test "deploy in job mode sleeps POST_DEPLOY_SLEEP_SUCCESS before exit" {
  export DEPLOY_MODE="job"
  run deploy
  [[ "$output" == *"sleeping 600 seconds before exit"* ]]
}

@test "deploy says second, not seconds, for a sleep of one" {
  export DEPLOY_MODE="job"
  export POST_DEPLOY_SLEEP_SUCCESS="1"
  run deploy
  [[ "$output" == *"Deployment complete - sleeping 1 second before exit..."* ]]
}

@test "deploy in job mode uses custom POST_DEPLOY_SLEEP_SUCCESS" {
  export DEPLOY_MODE="job"
  export POST_DEPLOY_SLEEP_SUCCESS="120"
  run deploy
  [[ "$output" == *"sleeping 120 seconds before exit"* ]]
}

@test "deploy in deployment mode sleeps forever" {
  install_mock_interruptible_sleep_killer  # Need killer to break infinite loop
  export DEPLOY_MODE="deployment"
  run deploy
  [[ "$output" == *"Deployment complete - sleeping forever to allow operator access..."* ]]
}

@test "deploy in job mode on error sleeps POST_DEPLOY_SLEEP_FAILURE before exit" {
  export DEPLOY_MODE="job"
  # Make apply-manifests fail to trigger error handler
  cat > "${TEST_MOCK_BIN}/apply-manifests" << 'MOCK'
#!/usr/bin/env bash
exit 56
MOCK
  chmod +x "${TEST_MOCK_BIN}/apply-manifests"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"Sleeping 86400 seconds before exit"* ]]
}

@test "deploy in job mode on error uses custom POST_DEPLOY_SLEEP_FAILURE" {
  export DEPLOY_MODE="job"
  export POST_DEPLOY_SLEEP_FAILURE="300"
  # Make apply-manifests fail to trigger error handler
  cat > "${TEST_MOCK_BIN}/apply-manifests" << 'MOCK'
#!/usr/bin/env bash
exit 56
MOCK
  chmod +x "${TEST_MOCK_BIN}/apply-manifests"
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"Sleeping 300 seconds before exit"* ]]
}

@test "deploy in deployment mode on error sleeps forever" {
  install_mock_interruptible_sleep_killer  # Need killer to break infinite loop
  export DEPLOY_MODE="deployment"
  # Make apply-manifests fail to trigger error handler
  cat > "${TEST_MOCK_BIN}/apply-manifests" << 'MOCK'
#!/usr/bin/env bash
exit 56
MOCK
  chmod +x "${TEST_MOCK_BIN}/apply-manifests"
  run deploy
  [[ "$output" == *"Sleeping forever for inspection"* ]]
}

# What children have delegated to a run-platform

# A run-platform whose seeded child has delegated one cluster-scoped resource
run_platform_with_a_delegating_seed() {
  run_platform_with_one_seed
  DELEGATED="${TEST_RUN_BASE}/cluster-scoped-on-behalf/run-env-child"
  DELEGATED_FILE="vendor-thing/${2:-clusterrole.yaml}"
  mkdir -p "${DELEGATED}/vendor-thing"
  printf 'apiVersion: rbac.authorization.k8s.io/v1\nkind: %s\nmetadata:\n  name: run-env-child:vendor-thing\n' "${1:-ClusterRole}" \
    > "${DELEGATED}/${DELEGATED_FILE}"
}

@test "deploy on a run-platform validates what a child delegated, then applies it before the rest and the seeds" {
  run_platform_with_a_delegating_seed
  run deploy
  [ "$status" -eq 0 ]
  [[ "$output" == *"Deployment complete"* ]]
  local dry_run own applied rest seed
  dry_run=$(line_of "--dry-run=server --server-side --field-manager=kaptain/env/run-env-child -f ${DELEGATED}/${DELEGATED_FILE}")
  own=$(line_of "-R -f ${SELF_SET}")
  applied=$(line_of "apply --server-side --field-manager=kaptain/env/run-env-child -R -f ${DELEGATED}")
  rest=$(line_of "-R -f ${STAGED}/")
  seed=$(line_of "-R -f ${SEED_SET}")
  [ "${dry_run}" -lt "${own}" ]
  [ "${own}" -lt "${applied}" ]
  [ "${applied}" -lt "${rest}" ]
  [ "${rest}" -lt "${seed}" ]
}

@test "deploy on a run-platform applies nothing when a child has delegated a CRD" {
  run_platform_with_a_delegating_seed CustomResourceDefinition customresourcedefinition-widget.yaml
  run deploy
  [ "$status" -ne 0 ]
  [[ "$output" == *"CRDs and Namespaces delegated by run-env-child: 1"* ]]
  [[ "$output" == *"Move them out of run-env-child and into the run-platform:"* ]]
  [[ "$output" == *"  - vendor-thing/customresourcedefinition-widget.yaml (CustomResourceDefinition)"* ]]
  run grep -- "-R -f" "${K_LOG}"
  [ "$status" -eq 1 ]
}

@test "deploy on an environment leaves its own on-behalf dir alone" {
  mkdir -p "${TEST_RUN_BASE}/cluster-scoped-on-behalf/vendor-thing"
  printf 'apiVersion: rbac.authorization.k8s.io/v1\nkind: ClusterRole\nmetadata:\n  name: run-test-env:vendor-thing\n' \
    > "${TEST_RUN_BASE}/cluster-scoped-on-behalf/vendor-thing/clusterrole.yaml"
  run deploy
  [ "$status" -eq 0 ]
  run grep -- "cluster-scoped-on-behalf" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}
