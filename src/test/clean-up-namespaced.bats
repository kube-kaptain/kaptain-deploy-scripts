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
CronJob|batch|cronjobs.batch|namespaced|true
Deployment|apps|deployments.apps|namespaced|true
PersistentVolumeClaim||persistentvolumeclaims|namespaced|true
Pod||pods|namespaced|true
ReplicaSet|apps|replicasets.apps|namespaced|true
ServiceAccount||serviceaccounts|namespaced|true
Service||services|namespaced|true
Widget|example.org|widgets.example.org|namespaced|true
EOF
  # What is not looked at in the ordinary way: two kinds clean up decides
  # about itself, and one a file names
  cat > "${CLEANUP}/excluded-kinds" << 'EOF'
ConfigMap||configmaps|namespaced|true|accumulates|built in
Job|batch|jobs.batch|namespaced|true|accumulates|built in
Lease|coordination.k8s.io|leases.coordination.k8s.io|namespaced|true|only ever generated|default.txt
EOF
  : > "${CLEANUP}/declared-namespaced"
  : > "${CLEANUP}/declared-cluster-scoped"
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

# Something declared and cluster-scoped: its kind, API group and name
declared_cluster_scoped() {
  echo "$1|$2|$3|$3/${1,,}.yaml" >> "${CLEANUP}/declared-cluster-scoped"
}

# Something in the namespace: its kind, its apiVersion and its name. Its uid is
# uid-<kind>-<name>. In front of it:
#
#   OWNERS="<kind> <apiVersion> <name>[ <uid>];..."   the owner references it
#       carries. The uid is the one live gives that owner, unless one is given.
#   APPLIED_BY=<field manager>    who applied it. OURS is the field manager a
#       deploy of this environment applies under.
#   LABELS=key=value,key=value    the labels it carries
#   ANNOTATIONS=key,key           the annotations it carries
#   VOLUME=<name>                 the volume a claim is bound to
OURS="kaptain/env/run-omg"
live() {
  local kind="$1"
  local api_version="$2"
  local name="$3"
  local owner=""
  if [[ -n "${OWNERS:-}" ]]; then
    local owner_kind owner_api_version owner_name owner_uid
    while IFS=' ' read -r owner_kind owner_api_version owner_name owner_uid; do
      owner+="${owner:+,}{\"apiVersion\":\"${owner_api_version}\",\"kind\":\"${owner_kind}\",\"name\":\"${owner_name}\",\"uid\":\"${owner_uid:-uid-${owner_kind}-${owner_name}}\"}"
    done <<< "${OWNERS//;/$'\n'}"
    owner=",\"ownerReferences\":[${owner}]"
  fi
  local applied_by=""
  if [[ -n "${APPLIED_BY:-}" ]]; then
    applied_by=",\"managedFields\":[{\"manager\":\"${APPLIED_BY}\",\"operation\":\"Apply\"}]"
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
  printf '{"apiVersion":"%s","kind":"%s","metadata":{"name":"%s","uid":"uid-%s-%s"%s%s%s%s},"spec":%s}' \
    "${api_version}" "${kind}" "${name}" "${kind}" "${name}" "${owner}" "${applied_by}" "${labels}" "${annotations}" "${spec}" \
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
  [ "$(grep -- "^delete " "${K_LOG}")" = "delete deployments.apps/old-api services/old-api widgets.example.org/stray --ignore-not-found --timeout=120s" ]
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

@test "clean-up-namespaced says so in chat when no namespaced kind is eligible at all" {
  : > "${CLEANUP}/eligible-namespaced"
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: No namespaced kind is eligible for clean up, nothing to check." ]
  [ ! -e "${K_LOG}" ]
}

@test "clean-up-namespaced says so in chat, once, when there is nothing to remove, whichever the policy" {
  local which
  for which in dryrun enabled; do
    rm -f "${SENT}"
    policy "${which}"
    live Deployment apps/v1 api
    run clean-up-namespaced
    [ "$status" -eq 0 ]
    [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  done
}

@test "clean-up-namespaced asks once, for the eligible kinds and Job and no others, and for the field managers kubectl would otherwise leave out" {
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${K_LOG}")" = "get cronjobs.batch,deployments.apps,persistentvolumeclaims,pods,replicasets.apps,serviceaccounts,services,widgets.example.org,jobs.batch -o json --show-managed-fields" ]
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
  grep -qxF -- "delete services/old-api --ignore-not-found --timeout=7s" "${K_LOG}"
}

@test "clean-up-namespaced keeps its working: what was live, every owner reference, what was kept, what goes with its owner and the candidates" {
  live Deployment apps/v1 api
  live Service v1 old-api
  live ServiceAccount v1 default
  OWNERS="Deployment apps/v1 api" live ReplicaSet apps/v1 api-7c9d8f5b6
  live Deployment apps/v1 old-api
  OWNERS="Deployment apps/v1 old-api" live ReplicaSet apps/v1 old-api-5d4c3b2a1
  OWNERS="ReplicaSet apps/v1 gone-1a2b3c4d5" live Pod v1 gone-1a2b3c4d5-z9y8x
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${WORKING}/candidates")" = "Deployment|old-api|deployments.apps
Pod|gone-1a2b3c4d5-z9y8x|pods
Service|old-api|services" ]
  [ "$(<"${WORKING}/left-alone")" = "ReplicaSet|api-7c9d8f5b6|owned by Deployment api
ServiceAccount|default|every namespace has one (default.txt)" ]
  [ "$(<"${WORKING}/goes-with-its-owner")" = "ReplicaSet|old-api-5d4c3b2a1|goes when Deployment old-api does" ]
  [ "$(<"${WORKING}/owners-not-gone-by")" = "Pod|gone-1a2b3c4d5-z9y8x|owner ReplicaSet gone-1a2b3c4d5 does not exist" ]
  grep -qxF "ReplicaSet|apps/v1|api-7c9d8f5b6|uid-ReplicaSet-api-7c9d8f5b6|||||" "${WORKING}/live"
  grep -qxF "uid-ReplicaSet-api-7c9d8f5b6|Deployment|apps/v1|api|uid-Deployment-api" "${WORKING}/owners"
}

@test "clean-up-namespaced lists on the console, in one message, everything it left alone that was not declared, and why" {
  policy dryrun "- kind: Service" "  name: envoy-gateway"
  volume pv-doomed Delete
  declared Service "" api
  live Deployment apps/v1 api
  live Service v1 api
  OWNERS="Deployment apps/v1 api" live ReplicaSet apps/v1 api-7c9d8f5b6
  OWNERS="ReplicaSet apps/v1 api-7c9d8f5b6" live Pod v1 api-7c9d8f5b6-x2k4q
  live ServiceAccount v1 default
  live Service v1 envoy-gateway
  VOLUME=pv-doomed live PersistentVolumeClaim v1 data-old-db-0
  live Service v1 stray
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [[ "$(<"${TEST_RUN_BASE}/work/container.log")" == *"LOG: Clean up left alone in the namespace: 5
  PersistentVolumeClaim data-old-db-0: removing it could destroy its data: volume pv-doomed, reclaim policy Delete
  Pod api-7c9d8f5b6-x2k4q: owned by ReplicaSet api-7c9d8f5b6
  ReplicaSet api-7c9d8f5b6: owned by Deployment api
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

# What is owned
#
# An owner reference keeps a thing only when it leads, however far up, to
# something declared. Anyone can write one onto anything, so one that leads
# nowhere keeps nothing.

@test "clean-up-namespaced leaves alone what something declared owns, all the way down" {
  live Deployment apps/v1 api
  OWNERS="Deployment apps/v1 api" live ReplicaSet apps/v1 api-7c9d8f5b6
  OWNERS="ReplicaSet apps/v1 api-7c9d8f5b6" live Pod v1 api-7c9d8f5b6-x2k4q
  live Pod v1 hand-made
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Pod hand-made" ]
  [ "$(<"${WORKING}/left-alone")" = "Pod|api-7c9d8f5b6-x2k4q|owned by ReplicaSet api-7c9d8f5b6
ReplicaSet|api-7c9d8f5b6|owned by Deployment api" ]
}

@test "clean-up-namespaced does not remove what something being removed owns, and leaves that to Kubernetes" {
  policy enabled
  live Deployment apps/v1 old-api
  OWNERS="Deployment apps/v1 old-api" live ReplicaSet apps/v1 old-api-5d4c3b2a1
  OWNERS="ReplicaSet apps/v1 old-api-5d4c3b2a1" live Pod v1 old-api-5d4c3b2a1-q7w8e
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Deployment old-api" ]
  [ "$(grep -c -- "^delete " "${K_LOG}")" -eq 1 ]
  [[ "$(<"${TEST_RUN_BASE}/work/container.log")" == *"LOG: Clean up leaves to Kubernetes what goes with its owner: 2
  Pod old-api-5d4c3b2a1-q7w8e: goes when ReplicaSet old-api-5d4c3b2a1 does
  ReplicaSet old-api-5d4c3b2a1: goes when Deployment old-api does"* ]]
}

@test "clean-up-namespaced removes something whose owner does not exist, and says on the console why the reference did not count" {
  OWNERS="ReplicaSet apps/v1 gone-1a2b3c4d5" live Pod v1 gone-1a2b3c4d5-z9y8x
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Pod gone-1a2b3c4d5-z9y8x" ]
  [[ "$(<"${TEST_RUN_BASE}/work/container.log")" == *"LOG: Clean up did not go by these owner references: 1
  Pod gone-1a2b3c4d5-z9y8x: owner ReplicaSet gone-1a2b3c4d5 does not exist"* ]]
}

@test "clean-up-namespaced goes by an owner's uid, so a reference to a declared thing's name alone keeps nothing" {
  live Deployment apps/v1 api
  OWNERS="Deployment apps/v1 api uid-of-an-api-that-was" live ReplicaSet apps/v1 api-0000000000
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${WORKING}/candidates")" = "ReplicaSet|api-0000000000|replicasets.apps" ]
  [ "$(<"${WORKING}/owners-not-gone-by")" = "ReplicaSet|api-0000000000|owner Deployment api does not exist" ]
}

@test "clean-up-namespaced removes something whose owner is there but not declared: the Namespace, or any ConfigMap" {
  OWNERS="Namespace v1 run-omg" live Pod v1 claims-the-namespace
  OWNERS="ConfigMap v1 kube-root-ca.crt" live Pod v1 claims-a-configmap
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Pod claims-a-configmap
  Pod claims-the-namespace" ]
  [ "$(<"${WORKING}/owners-not-gone-by")" = "Pod|claims-a-configmap|owner ConfigMap kube-root-ca.crt is not declared
Pod|claims-the-namespace|owner Namespace run-omg is not declared" ]
}

@test "clean-up-namespaced leaves alone whatever a declared custom resource owns, and what that owns in turn" {
  cat >> "${CLEANUP}/eligible-namespaced" << 'EOF'
Gateway|gateway.networking.k8s.io|gateways.gateway.networking.k8s.io|namespaced|true
EOF
  declared Gateway gateway.networking.k8s.io edge
  live Gateway gateway.networking.k8s.io/v1 edge
  OWNERS="Gateway gateway.networking.k8s.io/v1 edge" live Deployment apps/v1 envoy-edge
  OWNERS="Gateway gateway.networking.k8s.io/v1 edge" live Service v1 envoy-edge
  OWNERS="Gateway gateway.networking.k8s.io/v1 edge" live ServiceAccount v1 envoy-edge
  OWNERS="Deployment apps/v1 envoy-edge" live ReplicaSet apps/v1 envoy-edge-8b7a6c5d4
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "Deployment|envoy-edge|owned by Gateway edge
ReplicaSet|envoy-edge-8b7a6c5d4|owned by Deployment envoy-edge
ServiceAccount|envoy-edge|owned by Gateway edge
Service|envoy-edge|owned by Gateway edge" ]
}

@test "clean-up-namespaced leaves alone what a declared custom resource it does not ask for owns: one that is cluster-scoped" {
  declared_cluster_scoped GatewayClass gateway.networking.k8s.io edge
  OWNERS="GatewayClass gateway.networking.k8s.io/v1 edge" live Deployment apps/v1 envoy-edge
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "Deployment|envoy-edge|owned by GatewayClass edge" ]
}

@test "clean-up-namespaced leaves alone what a custom resource of a kind a file says is never looked at owns" {
  cat >> "${CLEANUP}/excluded-kinds" << 'EOF'
Kafka|kafka.strimzi.io|kafkas.kafka.strimzi.io|namespaced|true|managed by another team|platform.txt
EOF
  OWNERS="Kafka kafka.strimzi.io/v1beta2 events" live Service v1 events-bootstrap
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "Service|events-bootstrap|owned by Kafka events" ]
}

@test "clean-up-namespaced does not take a kind of Kubernetes' own to own what its controller never makes, declared or not" {
  declared ConfigMap "" settings
  live Deployment apps/v1 api
  OWNERS="Deployment apps/v1 api" live Pod v1 claims-the-deployment
  OWNERS="ConfigMap v1 settings" live Service v1 claims-a-declared-configmap
  OWNERS="Lease coordination.k8s.io/v1 leader" live Pod v1 claims-a-lease
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up would remove (dry run):
  Pod claims-a-lease
  Pod claims-the-deployment
  Service claims-a-declared-configmap" ]
  [ "$(<"${WORKING}/owners-not-gone-by")" = "Pod|claims-a-lease|owner Lease leader cannot own a Pod
Pod|claims-the-deployment|owner Deployment api cannot own a Pod
Service|claims-a-declared-configmap|owner ConfigMap settings cannot own a Service" ]
}

@test "owner_counts lets a kind of Kubernetes' own own just what its controller makes, and a custom resource anything" {
  source "${SCRIPTS_DIR}/lib/clean-up.bash"
  owner_counts Deployment apps ReplicaSet apps
  owner_counts ReplicaSet apps Pod ""
  owner_counts ReplicationController "" Pod ""
  owner_counts StatefulSet apps Pod ""
  owner_counts StatefulSet apps ControllerRevision apps
  owner_counts StatefulSet apps PersistentVolumeClaim ""
  owner_counts DaemonSet apps Pod ""
  owner_counts DaemonSet apps ControllerRevision apps
  owner_counts CronJob batch Job batch
  owner_counts Job batch Pod ""
  owner_counts Pod "" PersistentVolumeClaim ""
  owner_counts Rollout argoproj.io ReplicaSet apps
  owner_counts Gateway gateway.networking.k8s.io Deployment apps
  owner_counts Widget example.org ConfigMap ""

  run owner_counts Deployment apps Pod ""
  [ "$status" -eq 1 ]
  run owner_counts ConfigMap "" Service ""
  [ "$status" -eq 1 ]
  run owner_counts Namespace "" Pod ""
  [ "$status" -eq 1 ]
  run owner_counts Service "" Deployment apps
  [ "$status" -eq 1 ]
  run owner_counts Ingress networking.k8s.io Service ""
  [ "$status" -eq 1 ]
  # The same kind name in a group that is not Kubernetes' own is a custom resource
  run owner_counts Deployment example.org Pod ""
  [ "$status" -eq 0 ]
}

@test "clean-up-namespaced leaves alone what something the policy lists owns" {
  policy dryrun "- kind: Deployment" "  name: legacy-*"
  live Deployment apps/v1 legacy-api
  OWNERS="Deployment apps/v1 legacy-api" live ReplicaSet apps/v1 legacy-api-6f5e4d3c2
  OWNERS="ReplicaSet apps/v1 legacy-api-6f5e4d3c2" live Pod v1 legacy-api-6f5e4d3c2-m4n5b
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "Deployment|legacy-api|listed in cleanUp.additionalResources
Pod|legacy-api-6f5e4d3c2-m4n5b|owned by ReplicaSet legacy-api-6f5e4d3c2
ReplicaSet|legacy-api-6f5e4d3c2|owned by Deployment legacy-api" ]
}

@test "clean-up-namespaced leaves alone what a custom resource a file of resources never removed names owns" {
  with_more_exclusions "Widget|example.org|name|kept-*|kept on purpose"
  live Widget example.org/v1alpha1 kept-one
  OWNERS="Widget example.org/v1alpha1 kept-one" live Service v1 made-for-kept-one
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "Service|made-for-kept-one|owned by Widget kept-one
Widget|kept-one|kept on purpose (ours.txt)" ]
}

@test "clean-up-namespaced leaves alone something with several owners when any one of them keeps it" {
  live Deployment apps/v1 api
  OWNERS="Deployment apps/v1 gone;Deployment apps/v1 api" live ReplicaSet apps/v1 shared
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "ReplicaSet|shared|owned by Deployment api" ]
}

@test "clean-up-namespaced removes something itself when one owner is going and another stays, since Kubernetes would not" {
  policy enabled
  live Deployment apps/v1 old-api
  OWNERS="Deployment apps/v1 old-api;Namespace v1 run-omg" live Service v1 half-owned
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Deployment old-api
  Service half-owned" ]
}

@test "clean-up-namespaced is not caught by two things that own each other" {
  OWNERS="Service v1 second" live Service v1 first
  OWNERS="Service v1 first" live Service v1 second
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${WORKING}/candidates")" = "Service|second|services" ]
  [ "$(<"${WORKING}/goes-with-its-owner")" = "Service|first|goes when Service second does" ]
  [ "$(<"${WORKING}/owners-not-gone-by")" = "Service|second|owner Service first is owned by this in turn" ]
}

# Jobs
#
# Clean up asks for Jobs itself. One a deploy of this environment applied
# carries our field manager and is left for the clean up of accumulating Jobs.
# One a declared CronJob made is kept as anything owned is. Any other goes.

@test "clean-up-namespaced leaves alone a Job a deploy of this environment applied, and its pods" {
  APPLIED_BY="${OURS}" live Job batch/v1 migrate-1.4.2
  OWNERS="Job batch/v1 migrate-1.4.2" live Pod v1 migrate-1.4.2-h6j7k
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "Job|migrate-1.4.2|applied by a deploy of this environment, left for the clean up of accumulating Jobs
Pod|migrate-1.4.2-h6j7k|owned by Job migrate-1.4.2" ]
}

@test "clean-up-namespaced leaves alone a Job a declared CronJob made, and its pods" {
  declared CronJob batch run-omg
  live CronJob batch/v1 run-omg
  OWNERS="CronJob batch/v1 run-omg" APPLIED_BY="kubectl-create" live Job batch/v1 run-omg-reapply-1796500000
  OWNERS="Job batch/v1 run-omg-reapply-1796500000" live Pod v1 run-omg-reapply-1796500000-x2c3v
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove." ]
  [ "$(<"${WORKING}/left-alone")" = "Job|run-omg-reapply-1796500000|owned by CronJob run-omg
Pod|run-omg-reapply-1796500000-x2c3v|owned by Job run-omg-reapply-1796500000" ]
}

@test "clean-up-namespaced removes a Job no deploy of this environment applied and no declared CronJob made, and its pods go with it" {
  policy enabled
  APPLIED_BY="kubectl-create" live Job batch/v1 hand-made
  APPLIED_BY="kaptain/env/run-another" live Job batch/v1 from-another-environment
  OWNERS="Job batch/v1 hand-made" live Pod v1 hand-made-p9o8i
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Job from-another-environment
  Job hand-made" ]
  grep -qxF -- "delete jobs.batch/from-another-environment jobs.batch/hand-made --ignore-not-found --timeout=120s" "${K_LOG}"
  [ "$(<"${WORKING}/goes-with-its-owner")" = "Pod|hand-made-p9o8i|goes when Job hand-made does" ]
}

@test "clean-up-namespaced goes by the same field manager that apply and apply2 apply under" {
  local script
  for script in apply apply2; do
    grep -qF -- '--field-manager="kaptain/${ENVIRONMENT_TYPE:-}/${ENVIRONMENT:-}"' "${SCRIPTS_DIR}/${script}"
  done
  grep -qF 'our_manager="kaptain/${ENVIRONMENT_TYPE:-}/${ENVIRONMENT:-}"' "${SCRIPTS_DIR}/clean-up-namespaced"
}

# What runs this deploy

@test "clean-up-namespaced never removes what runs this deploy: the pod it is in and everything up its chain of owners" {
  policy enabled
  export HOSTNAME="run-omg-by-hand-t5r4e"
  APPLIED_BY="kubectl-create" live Job batch/v1 run-omg-by-hand
  OWNERS="Job batch/v1 run-omg-by-hand" live Pod v1 run-omg-by-hand-t5r4e
  APPLIED_BY="kubectl-create" live Job batch/v1 hand-made
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Job hand-made" ]
  [ "$(<"${WORKING}/left-alone")" = "Job|run-omg-by-hand|runs this deploy
Pod|run-omg-by-hand-t5r4e|runs this deploy" ]
}

@test "clean-up-namespaced says on the console when the pod it is running in is not among what is live" {
  export HOSTNAME="not-in-the-namespace"
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  grep -qF "The pod running this deploy (not-in-the-namespace) is not among what is live, so nothing is held back as running it" "${TEST_RUN_BASE}/work/container.log"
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
  grep -qxF -- "delete persistentvolumeclaims/data-old-db-0 --ignore-not-found --timeout=120s" "${K_LOG}"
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
  [ "$(<"${SENT}")" = "INFO: Clean up found no eligible namespaced resources to remove.
Left alone, removing it could destroy its data:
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

@test "clean-up-namespaced removes everything in one delete" {
  policy enabled
  live Service v1 one
  live Service v1 two
  live Service v1 three
  live Deployment apps/v1 old-api
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(grep -- "^delete " "${K_LOG}")" = "delete deployments.apps/old-api services/one services/three services/two --ignore-not-found --timeout=120s" ]
  [ "$(grep -c -- "^get " "${K_LOG}")" -eq 1 ]
}

@test "clean-up-namespaced asks what is still there when the delete fails, then fails saying what went and what did not" {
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
  grep -qxF -- "get deployments.apps/goes-too services/goes services/stuck --ignore-not-found -o json" "${K_LOG}"
}

@test "clean-up-namespaced tells something that did not go from something of another kind with the same name that did" {
  policy enabled
  live Service v1 old-api
  live Deployment apps/v1 old-api
  live Service v1 stray
  mkdir -p "${CLUSTER}/delete-fails/services"
  touch "${CLUSTER}/delete-fails/services/old-api"
  run clean-up-namespaced
  [ "$status" -eq 65 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Deployment old-api
  Service stray
ERROR: Clean up could not remove:
  Service old-api
Inspect ${WORKING}/delete.log" ]
}

@test "clean-up-namespaced does not fail when the delete says it failed and everything has gone" {
  policy enabled
  live Service v1 goes
  live Deployment apps/v1 goes-too
  touch "${CLUSTER}/delete-errors"
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Deployment goes-too
  Service goes" ]
  grep -qF "The delete said it failed, and everything it was asked to remove has gone - inspect ${WORKING}/delete.log" "${TEST_RUN_BASE}/work/container.log"
}

@test "clean-up-namespaced says what went is not known when the delete fails and what is still there cannot be read" {
  policy enabled
  live Service v1 goes
  live Service v1 stuck
  mkdir -p "${CLUSTER}/delete-fails"
  touch "${CLUSTER}/delete-fails/stuck" "${CLUSTER}/still-there-fails"
  run clean-up-namespaced
  [ "$status" -eq 65 ]
  [ "$(<"${SENT}")" = "ERROR: Clean up's delete failed, and what is still there could not be read, so what went is not known:
  Service goes
  Service stuck
Inspect ${WORKING}/delete.log" ]
}

@test "clean-up-namespaced does not fail when something it went to remove had already gone" {
  policy enabled
  live Service v1 goes
  live Service v1 gone-already
  mkdir -p "${CLUSTER}/delete-gone"
  touch "${CLUSTER}/delete-gone/gone-already"
  run clean-up-namespaced
  [ "$status" -eq 0 ]
  [ "$(<"${SENT}")" = "INFO: Clean up removed:
  Service goes
  Service gone-already" ]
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
