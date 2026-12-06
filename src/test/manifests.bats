#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for manifest preparation, validation, and application scripts.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  copy_fixture_manifests
  # Create work subdirs that deploy normally creates
  mkdir -p "${TEST_RUN_BASE}/work/manifests"
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl"
  export ENVIRONMENT="test-env"
  export ENVIRONMENT_TYPE="env"
}

teardown() {
  teardown_test_dirs
}

# prepare-manifests tests

@test "prepare-manifests copies manifests to work directory" {
  run prepare-manifests
  [ "$status" -eq 0 ]
  [ -f "${TEST_RUN_BASE}/work/manifests/configmap.yaml" ]
  [ -f "${TEST_RUN_BASE}/work/manifests/deployment.yaml" ]
}

@test "prepare-manifests fails if work dir missing" {
  rm -rf "${TEST_RUN_BASE}/work/manifests"
  run prepare-manifests
  [ "$status" -eq 42 ]
  [[ "$output" == *"does not exist"* ]]
}

# validate-manifests tests

@test "validate-manifests runs dry-run for each file" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  run validate-manifests
  [ "$status" -eq 0 ]
  grep -q "apply --dry-run=server --server-side --field-manager=kaptain/env/test-env -f" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "validate-manifests creates audit files" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  run validate-manifests
  [ "$status" -eq 0 ]
  [ -d "${TEST_RUN_BASE}/work/audit/validation" ]
  local count
  count=$(find "${TEST_RUN_BASE}/work/audit/validation" -name "*.txt" | wc -l)
  [ "${count}" -gt 0 ]
}

@test "validate-manifests fails with no manifests" {
  run validate-manifests
  [ "$status" -eq 48 ]
  [[ "$output" == *"No manifest files"* ]]
}

@test "validate-manifests reports validation failures" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  install_mock_k_failing_dry_run

  run validate-manifests
  [ "$status" -eq 55 ]
  [[ "$output" == *"Validation failed"* ]]
}

# validate-manifests: one call for every file, and a file by itself only when
# that one call did not vouch for it

# The dry-runs asked for, one call to a line
dry_runs() {
  grep -- "--dry-run=server" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "validate-manifests asks the cluster about every file in the one call when all of them pass" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/nested/deeper" far-down
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(dry_runs | wc -l)" -eq 1 ]
  [ "$(dry_runs)" = "apply --dry-run=server --server-side --field-manager=kaptain/env/test-env -f ${TEST_RUN_BASE}/work/manifests/configmap.yaml -f ${TEST_RUN_BASE}/work/manifests/deployment.yaml -f ${TEST_RUN_BASE}/work/manifests/nested/deeper/configmap-far-down.yaml" ]
  grep -qxF "INFO: Validated 3 files against the Kubernetes API - all passed" "${TEST_RUN_BASE}/work/notifications.log"
}

@test "validate-manifests keeps for each file what the cluster said of it, and the whole of the one call" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  run validate-manifests
  [ "$status" -eq 0 ]
  local audit="${TEST_RUN_BASE}/work/audit/validation"
  [ "$(<"${audit}/manifests_configmap.txt")" = "configmap/my-app-configmap serverside-applied (server dry run)" ]
  [ "$(<"${audit}/manifests_deployment.txt")" = "deployment.apps/my-app serverside-applied (server dry run)" ]
  [ "$(<"${audit}/all-at-once.out")" = "configmap/my-app-configmap serverside-applied (server dry run)
deployment.apps/my-app serverside-applied (server dry run)" ]
  [ ! -s "${audit}/all-at-once.err" ]
}

@test "validate-manifests asks again about only the file the one call did not vouch for, and says which it was" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a" child-a
  dry_run_refuses "${TEST_RUN_BASE}/work/manifests/deployment.yaml"

  run validate-manifests
  [ "$status" -eq 55 ]
  [ "$(dry_runs | wc -l)" -eq 2 ]
  [ "$(dry_runs | tail -n 1)" = "apply --dry-run=server --server-side --field-manager=kaptain/env/test-env -f ${TEST_RUN_BASE}/work/manifests/deployment.yaml" ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "ERROR: Validation failed: 1/3 files rejected
Failed files:
  - manifests/deployment.yaml
To inspect validation output:
  kubectl exec -it <pod> -- ls ${TEST_RUN_BASE}/work/audit/validation
  kubectl exec -it <pod> -- cat ${TEST_RUN_BASE}/work/audit/validation/<filename>.txt" ]
}

@test "validate-manifests keeps what the cluster said of a refused file by itself, and of the rest from the one call" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  dry_run_refuses "${TEST_RUN_BASE}/work/manifests/deployment.yaml"

  run validate-manifests
  [ "$status" -eq 55 ]
  local audit="${TEST_RUN_BASE}/work/audit/validation"
  [ "$(<"${audit}/manifests_deployment.txt")" = "Error from server (Invalid): Deployment \"my-app\" is invalid: spec: Invalid value: refused for the test" ]
  [ "$(<"${audit}/manifests_configmap.txt")" = "configmap/my-app-configmap serverside-applied (server dry run)" ]
  grep -qF "Deployment \"my-app\" is invalid" "${audit}/all-at-once.err"
}

@test "validate-manifests reports every refused file, in the order of the tree" {
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" one
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" two
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/nested" three
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" four
  dry_run_refuses "${TEST_RUN_BASE}/work/manifests/configmap-two.yaml"
  dry_run_refuses "${TEST_RUN_BASE}/work/manifests/nested/configmap-three.yaml"

  run validate-manifests
  [ "$status" -eq 55 ]
  [ "$(dry_runs | wc -l)" -eq 3 ]
  [[ "$output" == *"Validation failed: 2/4 files rejected
Failed files:
  - manifests/configmap-two.yaml
  - manifests/nested/configmap-three.yaml"* ]]
}

@test "validate-manifests asks about each by itself when two files declare the same object and the one call vouched for only one" {
  # The same kind and name twice: a pass of one cannot be told from a pass of
  # the other in what the one call says
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a" same-name
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-b" same-name
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" another
  dry_run_refuses "${TEST_RUN_BASE}/work/manifests/run-env-b/configmap-same-name.yaml"

  run validate-manifests
  [ "$status" -eq 55 ]
  [ "$(dry_runs | wc -l)" -eq 3 ]
  [[ "$output" == *"Validation failed: 1/3 files rejected
Failed files:
  - manifests/run-env-b/configmap-same-name.yaml"* ]]
}

@test "validate-manifests passes two files declaring the same object when the one call vouched for both" {
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a" same-name
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-b" same-name
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(dry_runs | wc -l)" -eq 1 ]
}

@test "validate-manifests asks by itself about a file with no kind or no name, which the one call cannot vouch for by name" {
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" named
  printf 'apiVersion: v1\nmetadata:\n  name: kindless\n' > "${TEST_RUN_BASE}/work/manifests/kind-only-inside-missing.yaml"
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(dry_runs | wc -l)" -eq 2 ]
  [ "$(dry_runs | tail -n 1)" = "apply --dry-run=server --server-side --field-manager=kaptain/env/test-env -f ${TEST_RUN_BASE}/work/manifests/kind-only-inside-missing.yaml" ]
}

@test "validate-manifests asks about every file by itself when the one call vouches for none, and reports them all" {
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" one
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" two
  install_mock_k_failing_dry_run

  run validate-manifests
  [ "$status" -eq 55 ]
  [ "$(dry_runs | wc -l)" -eq 3 ]
  [[ "$output" == *"Validation failed: 2/2 files rejected"* ]]
}

# validate-manifests: only a run-platform may bring CRDs or Namespaces
#
# split-manifests puts every CRD it finds in the crds stage and every Namespace
# in the namespaces stage, so on an environment deploy both stages have to be
# empty. The build is meant to refuse them first; this is the second lock.

write_staged_crd() {
  local relative="$1"
  local file="${TEST_RUN_BASE}/work/stages/crds/${relative}"
  mkdir -p "$(dirname "${file}")"
  printf 'apiVersion: apiextensions.k8s.io/v1\nkind: CustomResourceDefinition\nmetadata:\n  name: widgets.example.com\n' > "${file}"
}

write_staged_namespace() {
  local relative="$1"
  local file="${TEST_RUN_BASE}/work/stages/namespaces/${relative}"
  mkdir -p "$(dirname "${file}")"
  printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: somewhere\n' > "${file}"
}

@test "validate-manifests fails an environment deploy that holds a Namespace" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_staged_namespace app-one/namespace.yaml
  run validate-manifests
  [ "$status" -eq 52 ]
  [[ "$output" == *"Namespaces in a env deploy: 1"* ]]
  [[ "$output" == *"Namespaces belong to the cluster, not to an environment. Only the run-platform manages them. Move them out of test-env and into the run-platform:"* ]]
  [[ "$output" == *"  - app-one/namespace.yaml"* ]]
}

@test "validate-manifests lists every Namespace an environment deploy holds" {
  write_staged_namespace app-one/namespace.yaml
  write_staged_namespace app-two/nested/namespace-another.yaml
  write_staged_namespace namespace-shared.yaml
  run validate-manifests
  [ "$status" -eq 52 ]
  [[ "$output" == *"Namespaces in a env deploy: 3"* ]]
  [[ "$output" == *"  - app-one/namespace.yaml"* ]]
  [[ "$output" == *"  - app-two/nested/namespace-another.yaml"* ]]
  [[ "$output" == *"  - namespace-shared.yaml"* ]]
}

@test "validate-manifests refuses an environment's Namespaces before asking the cluster anything" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_staged_namespace app-one/namespace.yaml
  run validate-manifests
  [ "$status" -eq 52 ]
  [ ! -f "${TEST_RUN_BASE}/work/k-commands.log" ]
}

@test "validate-manifests lets a run-platform deploy hold Namespaces" {
  export ENVIRONMENT_TYPE="meta-env"
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_staged_namespace run-env-a/namespace.yaml
  run validate-manifests
  [ "$status" -eq 0 ]
}

@test "validate-manifests passes an environment deploy whose namespaces and crds stages are empty" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  mkdir -p "${TEST_RUN_BASE}/work/stages/namespaces" "${TEST_RUN_BASE}/work/stages/crds"
  run validate-manifests
  [ "$status" -eq 0 ]
}

@test "validate-manifests fails an environment deploy that holds a CRD" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_staged_crd app-one/customresourcedefinition-widget.yaml
  run validate-manifests
  [ "$status" -eq 52 ]
  [[ "$output" == *"CRDs in a env deploy: 1"* ]]
  [[ "$output" == *"CRDs belong to the cluster, not to an environment. Only the run-platform manages them. Move them out of test-env and into the run-platform:"* ]]
  [[ "$output" == *"  - app-one/customresourcedefinition-widget.yaml"* ]]
  [ ! -f "${TEST_RUN_BASE}/work/k-commands.log" ]
}

@test "validate-manifests reports an environment's CRDs and its Namespaces together" {
  write_staged_crd app-one/customresourcedefinition-widget.yaml
  write_staged_namespace app-one/namespace.yaml
  run validate-manifests
  [ "$status" -eq 52 ]
  [[ "$output" == *"CRDs in a env deploy: 1"* ]]
  [[ "$output" == *"Namespaces in a env deploy: 1"* ]]
}

@test "validate-manifests lets a run-platform deploy hold CRDs" {
  export ENVIRONMENT_TYPE="meta-env"
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_staged_crd app-one/customresourcedefinition-widget.yaml
  run validate-manifests
  [ "$status" -eq 0 ]
}

# validate-manifests kind pre-check tests
#
# An unresolvable kind makes kubectl throw away its discovery cache and refetch
# the full OpenAPI document, per file. One discovery read per distinct
# apiVersion up front instead, and nothing reaches the dry-run until it passes.

write_manifest() {
  local file="$1"
  local api_version="$2"
  local kind="$3"
  mkdir -p "$(dirname "${file}")"
  printf 'apiVersion: %s\nkind: %s\nmetadata:\n  name: %s\n' \
    "${api_version}" "${kind}" "$(basename "${file}" .yaml)" > "${file}"
}

write_widget_crd() {
  local file="$1"
  mkdir -p "$(dirname "${file}")"
  cat > "${file}" << 'YAML'
apiVersion: apiextensions.k8s.io/v1
kind: CustomResourceDefinition
metadata:
  name: widgets.example.com
spec:
  group: example.com
  scope: Namespaced
  names:
    kind: Widget
    plural: widgets
  versions:
    - name: v1
      served: true
      storage: true
    - name: v2
      served: true
      storage: false
YAML
}

@test "validate-manifests fails before any dry-run when a group is not served" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget.yaml" example.com/v1 Widget
  run validate-manifests
  [ "$status" -eq 50 ]
  [[ "$output" == *"manifests/widget.yaml: example.com/v1 Widget"* ]]
  ! grep -q -- "--dry-run" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "validate-manifests fails on a kind missing from a group that is served" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/nonsense.yaml" v1 Nonsense
  run validate-manifests
  [ "$status" -eq 50 ]
  [[ "$output" == *"manifests/nonsense.yaml: v1 Nonsense"* ]]
}

@test "validate-manifests lists every unserved kind at once" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget.yaml" example.com/v1 Widget
  write_manifest "${TEST_RUN_BASE}/work/manifests/gadget.yaml" other.example.com/v1 Gadget
  run validate-manifests
  [ "$status" -eq 50 ]
  [[ "$output" == *"Kinds not served by this cluster: 2"* ]]
  [[ "$output" == *"manifests/gadget.yaml: other.example.com/v1 Gadget"* ]]
  [[ "$output" == *"manifests/widget.yaml: example.com/v1 Widget"* ]]
}

@test "validate-manifests passes a kind the cluster serves" {
  serve_discovery /apis/example.com/v1 Widget
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget.yaml" example.com/v1 Widget
  run validate-manifests
  [ "$status" -eq 0 ]
  grep -q -- "--dry-run=server .* -f ${TEST_RUN_BASE}/work/manifests/widget.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
}

# How it asks: one list of everything the cluster serves, which settles every
# kind in it, and then one read for each API version that still has a kind
# unaccounted for. The list only names the version of a kind the cluster
# prefers, and says nothing of an API group that could not be read.

# What it asked the cluster before any dry-run, one call to a line
asked_which_kinds() {
  grep -v -- "--dry-run" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "validate-manifests asks the cluster once which kinds it serves, however many API versions are declared" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_manifest "${TEST_RUN_BASE}/work/manifests/configmap-second.yaml" v1 ConfigMap
  write_manifest "${TEST_RUN_BASE}/work/manifests/nested/configmap-third.yaml" v1 ConfigMap
  write_manifest "${TEST_RUN_BASE}/work/manifests/deployment-second.yaml" apps/v1 Deployment
  write_manifest "${TEST_RUN_BASE}/work/manifests/ingress-front.yaml" networking.k8s.io/v1 Ingress
  write_manifest "${TEST_RUN_BASE}/work/manifests/role-reader.yaml" rbac.authorization.k8s.io/v1 Role
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(asked_which_kinds)" = "api-resources --no-headers" ]
}

@test "validate-manifests asks about an API version by itself only when the one list left a kind of it unaccounted for" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  serve_discovery /apis/example.com/v1 Widget
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget.yaml" example.com/v1 Widget
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(asked_which_kinds)" = "api-resources --no-headers
get --raw /apis/example.com/v1" ]
}

@test "validate-manifests asks about each API version by itself when the cluster's list cannot be had at all" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  touch "${TEST_RUN_BASE}/work/mock-k-cluster/api-resources-fails"
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(asked_which_kinds | LC_ALL=C sort)" = "api-resources --no-headers
get --raw /api/v1
get --raw /apis/apps/v1" ]
  grep -qF "unable to retrieve the complete list of server APIs" "${TEST_RUN_BASE}/work/audit/validation/api-resources.err"
}

@test "validate-manifests takes what the cluster's list did say when it failed part way, and asks only about the rest" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  # A list with the core group in it and then an error: an API group somewhere
  # in the cluster is down, as kubectl reports that
  cat > "${TEST_MOCK_BIN}/k" << 'MOCK'
#!/usr/bin/env bash
if [[ "$1" == "api-resources" ]]; then
  echo "$@" >> "${RUN_BASE_PATH}/work/k-commands.log"
  echo "configmaps   cm   v1   true   ConfigMap"
  echo "error: unable to retrieve the complete list of server APIs: metrics.k8s.io/v1beta1: stale GroupVersion discovery" >&2
  exit 1
fi
exec "${TEST_MOCK_BIN}/k-standard" "$@"
MOCK
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(asked_which_kinds)" = "api-resources --no-headers
get --raw /apis/apps/v1" ]
}

@test "validate-manifests keeps what the cluster's list said" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  run validate-manifests
  [ "$status" -eq 0 ]
  grep -q "ConfigMap$" "${TEST_RUN_BASE}/work/audit/validation/api-resources.out"
  [ ! -s "${TEST_RUN_BASE}/work/audit/validation/api-resources.err" ]
}

@test "validate-manifests accepts a kind the set installs itself as a CRD" {
  write_widget_crd "${TEST_RUN_BASE}/work/manifests/customresourcedefinition-widget.yaml"
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget.yaml" example.com/v1 Widget
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget-two.yaml" example.com/v2 Widget
  run validate-manifests
  [ "$status" -eq 0 ]
  [[ "$output" == *"Validated 3 files"* ]]
}

@test "validate-manifests does not ask about an apiVersion its own CRD defines" {
  write_widget_crd "${TEST_RUN_BASE}/work/manifests/customresourcedefinition-widget.yaml"
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget.yaml" example.com/v1 Widget
  run validate-manifests
  [ "$status" -eq 0 ]
  run grep -- "get --raw" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "validate-manifests asks once about an API version the list left unaccounted for, however many files declare it" {
  serve_discovery /apis/example.com/v1 Widget Gadget
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget.yaml" example.com/v1 Widget
  write_manifest "${TEST_RUN_BASE}/work/manifests/widget-second.yaml" example.com/v1 Widget
  write_manifest "${TEST_RUN_BASE}/work/manifests/nested/gadget.yaml" example.com/v1 Gadget
  run validate-manifests
  [ "$status" -eq 0 ]
  [ "$(grep -c -- "get --raw" "${TEST_RUN_BASE}/work/k-commands.log")" -eq 1 ]
}

@test "validate-manifests pre-checks a run-platform's child sets within the tree" {
  export ENVIRONMENT_TYPE="meta-env"
  write_manifest "${TEST_RUN_BASE}/work/manifests/run-platform-own/configmap-own-thing.yaml" v1 ConfigMap
  write_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a/widget.yaml" example.com/v1 Widget
  run validate-manifests
  [ "$status" -eq 50 ]
  [[ "$output" == *"manifests/run-env-a/widget.yaml: example.com/v1 Widget"* ]]
}

@test "validate-manifests leaves a document with no kind to the dry-run" {
  printf 'apiVersion: v1\nmetadata:\n  name: kindless\n' > "${TEST_RUN_BASE}/work/manifests/kindless.yaml"
  run validate-manifests
  [ "$status" -eq 0 ]
  grep -q -- "-f ${TEST_RUN_BASE}/work/manifests/kindless.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
}

# validate-manifests: a Pod declared by itself
#
# Nothing looks after a Pod that is declared on its own, so the set may not
# hold one. What runs pods is declared instead.

REFUSED_PODS="A Pod on its own has nothing to replace it when it dies or its node goes, and nothing to roll it over when it changes. Declare a Deployment, StatefulSet, DaemonSet or Job to run it instead:"

@test "validate-manifests refuses a Pod declared by itself" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_manifest "${TEST_RUN_BASE}/work/manifests/pod-probe.yaml" v1 Pod
  run validate-manifests
  [ "$status" -eq 51 ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "ERROR: Pods declared by themselves: 1
${REFUSED_PODS}
  - manifests/pod-probe.yaml" ]
}

@test "validate-manifests lists every Pod declared by itself at once, wherever in the tree it is" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/pod-probe.yaml" v1 Pod
  write_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a/tools/pod-shell.yaml" v1 Pod
  write_manifest "${TEST_RUN_BASE}/work/manifests/configmap-settings.yaml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "ERROR: Pods declared by themselves: 2
${REFUSED_PODS}
  - manifests/pod-probe.yaml
  - manifests/run-env-a/tools/pod-shell.yaml" ]
}

@test "validate-manifests refuses a Pod before asking the cluster anything" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/pod-probe.yaml" v1 Pod
  run validate-manifests
  [ "$status" -eq 51 ]
  [ ! -e "${TEST_RUN_BASE}/work/k-commands.log" ]
}

@test "validate-manifests does not take the pod template of a Deployment for a Pod" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  run validate-manifests
  [ "$status" -eq 0 ]
}

@test "validate-manifests does not take a custom kind called Pod in another API group for one" {
  serve_discovery /apis/example.com/v1 Pod
  write_manifest "${TEST_RUN_BASE}/work/manifests/pod-of-another-sort.yaml" example.com/v1 Pod
  run validate-manifests
  [ "$status" -eq 0 ]
}

# validate-manifests set shape tests
#
# The first check of all: one spelling of the extension, one document per file.
# kubectl reads .yaml, .yml and .json from a directory and only in lowercase,
# so anything else is either applied unvalidated or silently not applied.

@test "validate-manifests rejects a .yml file" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_manifest "${TEST_RUN_BASE}/work/manifests/sneaky.yml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/sneaky.yml"* ]]
}

@test "validate-manifests rejects a .json file" {
  printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"j"}}\n' \
    > "${TEST_RUN_BASE}/work/manifests/sneaky.json"
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/sneaky.json"* ]]
}

@test "validate-manifests rejects an uppercase .YAML that kubectl would skip" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/shouty.YAML" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/shouty.YAML"* ]]
}

@test "validate-manifests rejects a disabled manifest left in the set" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/configmap-old.yaml.disabled" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/configmap-old.yaml.disabled"* ]]
}

@test "validate-manifests lists every rejected file at once" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/one.yml" v1 ConfigMap
  write_manifest "${TEST_RUN_BASE}/work/manifests/nested/two.yml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"not .yaml: 2"* ]]
  [[ "$output" == *"manifests/nested/two.yml"* ]]
  [[ "$output" == *"manifests/one.yml"* ]]
}

@test "validate-manifests rejects the set before asking the cluster anything" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/sneaky.yml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [ ! -f "${TEST_RUN_BASE}/work/k-commands.log" ]
}

# Dot files and dot dirs: kubectl reads them like any other, so none may be in
# the set, whatever it is and wherever it is

DOT_WHY="kubectl reads a dot file or a dot dir like any other, so one could be applied without anyone meaning it to be. Remove them from the set:"

@test "validate-manifests rejects a dot .yaml file nested in a set, which kubectl would apply" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/configmap-settings.yaml" v1 ConfigMap
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/.configmap-old.yaml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "ERROR: Dot files and dot dirs in the set: 1
${DOT_WHY}
  - manifests/app/.configmap-old.yaml" ]
}

@test "validate-manifests rejects a dot dir once, saying how many files are inside it however deep" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  local number
  for number in 1 2 3 4; do
    write_manifest "${TEST_RUN_BASE}/work/manifests/app/.hidden/configmap-${number}.yaml" v1 ConfigMap
  done
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/.hidden/deeper/configmap-5.yaml" v1 ConfigMap
  printf 'notes\n' > "${TEST_RUN_BASE}/work/manifests/app/.hidden/deeper/notes.txt"
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/.hidden/.deeper-still/configmap-7.yaml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "ERROR: Dot files and dot dirs in the set: 1
${DOT_WHY}
  - manifests/app/.hidden/ (with 7 files inside)" ]
}

@test "validate-manifests says 1 file, not 1 files, and 0 files for a dot dir with nothing in it" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/.one/configmap.yaml" v1 ConfigMap
  mkdir -p "${TEST_RUN_BASE}/work/manifests/app/.none"
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"  - manifests/app/.none/ (with 0 files inside)"* ]]
  [[ "$output" == *"  - manifests/app/.one/ (with 1 file inside)"* ]]
}

@test "validate-manifests rejects dot files and dot dirs at the top of the set too" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  printf 'finder\n' > "${TEST_RUN_BASE}/work/manifests/.DS_Store"
  mkdir -p "${TEST_RUN_BASE}/work/manifests/.hidden"
  printf 'notes\n' > "${TEST_RUN_BASE}/work/manifests/.hidden/scratch.txt"
  run validate-manifests
  [ "$status" -eq 51 ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "ERROR: Dot files and dot dirs in the set: 2
${DOT_WHY}
  - manifests/.DS_Store
  - manifests/.hidden/ (with 1 file inside)" ]
}

@test "validate-manifests lists a dot file as a dot file only, whatever it ends in" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  printf 'keep\n' > "${TEST_RUN_BASE}/work/manifests/.gitkeep"
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"  - manifests/.gitkeep"* ]]
  [[ "$output" != *"not .yaml"* ]]
}

@test "validate-manifests lists dot entries and files that are not .yaml together before failing" {
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/.configmap-old.yaml" v1 ConfigMap
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/sneaky.yml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [ "$(<"${TEST_RUN_BASE}/work/notifications.log")" = "ERROR: Dot files and dot dirs in the set: 1
${DOT_WHY}
  - manifests/app/.configmap-old.yaml
ERROR: Files in the set that are not .yaml: 1
Rename them, or keep them out of the set:
  - manifests/app/sneaky.yml" ]
}

@test "validate-manifests rejects a dot file before asking the cluster anything" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_manifest "${TEST_RUN_BASE}/work/manifests/app/.configmap-old.yaml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [ ! -f "${TEST_RUN_BASE}/work/k-commands.log" ]
}

@test "validate-manifests does not take a dot in the middle of a name for a dot file" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_manifest "${TEST_RUN_BASE}/work/manifests/app.v2/configmap-settings.v2.yaml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 0 ]
}

@test "validate-manifests rejects a README left in the set" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  printf 'notes\n' > "${TEST_RUN_BASE}/work/manifests/README.md"
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/README.md"* ]]
}

@test "validate-manifests rejects a multi-document file" {
  {
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: first\n'
    printf -- '---\n'
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: second\n'
  } > "${TEST_RUN_BASE}/work/manifests/multi.yaml"
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/multi.yaml: 2 documents"* ]]
}

@test "validate-manifests rejects a trailing separator as a second document" {
  {
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: only\n'
    printf -- '---\n'
  } > "${TEST_RUN_BASE}/work/manifests/configmap-trailing-separator.yaml"
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/configmap-trailing-separator.yaml: 2 documents"* ]]
}

@test "validate-manifests allows a lone leading separator" {
  {
    printf -- '---\n'
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: only\n'
  } > "${TEST_RUN_BASE}/work/manifests/configmap-leading-separator.yaml"
  run validate-manifests
  [ "$status" -eq 0 ]
}

@test "validate-manifests allows --- inside a block scalar" {
  cat > "${TEST_RUN_BASE}/work/manifests/configmap-docs.yaml" << 'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: docs
data:
  readme.md: |
    Title
    ---
    Body
YAML
  run validate-manifests
  [ "$status" -eq 0 ]
}

@test "validate-manifests checks a run-platform's child sets for shape within the tree" {
  export ENVIRONMENT_TYPE="meta-env"
  write_manifest "${TEST_RUN_BASE}/work/manifests/run-platform-own/configmap-own-thing.yaml" v1 ConfigMap
  write_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a/child.yml" v1 ConfigMap
  run validate-manifests
  [ "$status" -eq 51 ]
  [[ "$output" == *"manifests/run-env-a/child.yml"* ]]
}

# validate-manifests reads the complete tree and nothing else
#
# split-manifests copies every file out of work/manifests into the dir of the
# step that applies it. Those dirs hold nothing the tree does not, so the tree
# is validated once and the copies are never read here, on any kind of deploy.

write_set_manifest() {
  local dir="$1"
  local name="$2"
  mkdir -p "${dir}"
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: %s\n' "${name}" > "${dir}/configmap-${name}.yaml"
}

@test "validate-manifests validates a run-platform's own and child sets as part of the tree" {
  export ENVIRONMENT_TYPE="meta-env"
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-platform-own" own-thing
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a" child-a
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-b" child-b
  run validate-manifests
  [ "$status" -eq 0 ]
  grep -q -- "-f ${TEST_RUN_BASE}/work/manifests/run-platform-own/configmap-own-thing.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
  grep -q -- "-f ${TEST_RUN_BASE}/work/manifests/run-env-a/configmap-child-a.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
  grep -q -- "-f ${TEST_RUN_BASE}/work/manifests/run-env-b/configmap-child-b.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "validate-manifests validates nested files within a child set" {
  export ENVIRONMENT_TYPE="meta-env"
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a/nested/deeper" buried
  run validate-manifests
  [ "$status" -eq 0 ]
  grep -q -- "-f ${TEST_RUN_BASE}/work/manifests/run-env-a/nested/deeper/configmap-buried.yaml" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "validate-manifests does not read the split dirs on a run-platform deploy" {
  export ENVIRONMENT_TYPE="meta-env"
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_set_manifest "${TEST_RUN_BASE}/work/self" own-thing
  write_set_manifest "${TEST_RUN_BASE}/work/seed/run-env-a" child-a
  write_set_manifest "${TEST_RUN_BASE}/work/stages/deploy" staged
  run validate-manifests
  [ "$status" -eq 0 ]
  run grep -E "work/(self|seed|stages)/" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "validate-manifests does not read the split dirs on an environment deploy" {
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  write_set_manifest "${TEST_RUN_BASE}/work/self" own-thing
  write_set_manifest "${TEST_RUN_BASE}/work/seed/run-env-a" child-a
  write_set_manifest "${TEST_RUN_BASE}/work/stages/deploy" staged
  run validate-manifests
  [ "$status" -eq 0 ]
  run grep -E "work/(self|seed|stages)/" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "validate-manifests fails with an empty tree even when a split dir holds manifests" {
  export ENVIRONMENT_TYPE="meta-env"
  write_set_manifest "${TEST_RUN_BASE}/work/self" own-thing
  write_set_manifest "${TEST_RUN_BASE}/work/stages/deploy" staged
  run validate-manifests
  [ "$status" -eq 48 ]
  [[ "$output" == *"No manifest files"* ]]
}

@test "validate-manifests keeps audit files from different child sets apart" {
  export ENVIRONMENT_TYPE="meta-env"
  write_set_manifest "${TEST_RUN_BASE}/work/manifests" same-name
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-platform-own" same-name
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a" same-name
  run validate-manifests
  [ "$status" -eq 0 ]
  [ -f "${TEST_RUN_BASE}/work/audit/validation/manifests_configmap-same-name.txt" ]
  [ -f "${TEST_RUN_BASE}/work/audit/validation/manifests_run-platform-own_configmap-same-name.txt" ]
  [ -f "${TEST_RUN_BASE}/work/audit/validation/manifests_run-env-a_configmap-same-name.txt" ]
}

@test "validate-manifests names the child set when one of its manifests fails" {
  export ENVIRONMENT_TYPE="meta-env"
  write_set_manifest "${TEST_RUN_BASE}/work/manifests/run-env-a" child-a
  install_mock_k_failing_dry_run

  run validate-manifests
  [ "$status" -ne 0 ]
  [[ "$output" == *"manifests/run-env-a/configmap-child-a.yaml"* ]]
}

# apply-manifests tests
#
# It applies the deploy stage, which split-manifests fills from the complete
# tree, and never the tree itself: on a run-platform that would apply its own
# set and its seeded children too.

stage_fixture_manifests() {
  mkdir -p "${TEST_RUN_BASE}/work/stages/deploy"
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/stages/deploy/"
}

@test "apply-manifests calls k apply" {
  stage_fixture_manifests
  run apply-manifests
  [ "$status" -eq 0 ]
  grep -q "apply --server-side --field-manager=kaptain/env/test-env -R -f" "${TEST_RUN_BASE}/work/k-commands.log"
}

@test "apply-manifests applies the deploy stage, not the complete tree" {
  stage_fixture_manifests
  cp "${TEST_RUN_BASE}/manifests/"* "${TEST_RUN_BASE}/work/manifests/"
  run apply-manifests
  [ "$status" -eq 0 ]
  grep -q -- "-R -f ${TEST_RUN_BASE}/work/stages/deploy/" "${TEST_RUN_BASE}/work/k-commands.log"
  run grep -- "-f ${TEST_RUN_BASE}/work/manifests" "${TEST_RUN_BASE}/work/k-commands.log"
  [ "$status" -eq 1 ]
}

@test "apply-manifests creates audit log" {
  stage_fixture_manifests
  run apply-manifests
  [ "$status" -eq 0 ]
  [ -f "${TEST_RUN_BASE}/work/audit/apply.log" ]
}

@test "apply-manifests notifies on success" {
  stage_fixture_manifests
  run apply-manifests
  [ "$status" -eq 0 ]
  [[ "$output" =~ Main\ deploy\ performed\ in\ [0-9]+\ seconds?\. ]]
}

@test "apply-manifests records when the main deploy began" {
  stage_fixture_manifests
  install_mock_clock
  clock_reads 1234
  run apply-manifests
  [ "$status" -eq 0 ]
  [ "$(<"${TEST_RUN_BASE}/work/main-deploy-began")" = "1234" ]
  [[ "$output" == *"Main deploy performed in 0 seconds."* ]]
}

@test "apply-manifests reports failure" {
  stage_fixture_manifests
  cat > "${TEST_MOCK_BIN}/k" << 'MOCK'
#!/usr/bin/env bash
echo "$@" >> "${RUN_BASE_PATH}/work/k-commands.log"
if [[ "$*" == *"apply --server-side"* ]] && [[ "$*" != *"--dry-run"* ]]; then
  echo "apply error" >&2
  exit 1
fi
echo "mock: $*"
MOCK
  chmod +x "${TEST_MOCK_BIN}/k"

  run apply-manifests
  [ "$status" -ne 0 ]
  [[ "$output" == *"Apply failed"* ]]
}
