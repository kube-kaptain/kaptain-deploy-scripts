#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for OCI image scanning and comparison scripts.

load test_helper

setup() {
  setup_test_dirs
  install_mock_k
  install_mock_notify
  mkdir -p "${TEST_RUN_BASE}/work/audit/kubectl"
}

teardown() {
  teardown_test_dirs
}

# scan-images tests

@test "scan-images requires label argument" {
  run scan-images
  [ "$status" -eq 42 ]
  [[ "$output" == *"Usage:"* ]]
}

@test "scan-images creates output directory" {
  run scan-images "before"
  [ "$status" -eq 0 ]
  [ -d "${TEST_RUN_BASE}/work/baseline/oci-images" ]
}

@test "scan-images creates unsorted and sorted files" {
  run scan-images "before"
  [ "$status" -eq 0 ]
  [ -f "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-unsorted" ]
  [ -f "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-sorted" ]
}

# Something in the namespace, as the cluster would give it: a name to keep it
# under, and the object as JSON
live() {
  mkdir -p "${TEST_RUN_BASE}/work/mock-k-cluster/namespace"
  printf '%s' "$2" > "${TEST_RUN_BASE}/work/mock-k-cluster/namespace/$1"
}

# A workload with its pod template where a Deployment has it: kind, name, and
# the images of its containers
workload_running() {
  local kind="$1"
  local name="$2"
  shift 2
  local containers=""
  local image
  for image in "$@"; do
    containers+="${containers:+,}{\"name\":\"c\",\"image\":\"${image}\"}"
  done
  live "${kind}-${name}" "{\"kind\":\"${kind}\",\"metadata\":{\"name\":\"${name}\"},\"spec\":{\"template\":{\"spec\":{\"containers\":[${containers}]}}}}"
}

sorted() {
  cat "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-$1-sorted"
}

@test "scan-images asks the cluster once, for every kind that runs images" {
  run scan-images "after"
  [ "$status" -eq 0 ]
  [ "$(<"${TEST_RUN_BASE}/work/k-commands.log")" = "get deployments,statefulsets,daemonsets,jobs,cronjobs,replicasets,pods -o json" ]
}

@test "scan-images takes the images of every workload kind's containers" {
  workload_running Deployment api ghcr.io/org/api:1.2.3 envoy:1.30
  workload_running StatefulSet db postgres:16
  workload_running DaemonSet agent ghcr.io/org/agent:4
  workload_running Job migrate ghcr.io/org/migrate:5
  live CronJob-nightly '{"kind":"CronJob","metadata":{"name":"nightly"},"spec":{"jobTemplate":{"spec":{"template":{"spec":{"containers":[{"name":"c","image":"ghcr.io/org/reports:2.0"}]}}}}}}'
  run scan-images "test"
  [ "$status" -eq 0 ]
  [ "$(sorted test)" = "envoy:1.30
ghcr.io/org/agent:4
ghcr.io/org/api:1.2.3
ghcr.io/org/migrate:5
ghcr.io/org/reports:2.0
postgres:16" ]
}

@test "scan-images takes init and ephemeral containers' images as well as the containers'" {
  live Deployment-api '{"kind":"Deployment","metadata":{"name":"api"},"spec":{"template":{"spec":{"initContainers":[{"name":"wait","image":"busybox:1.36"}],"containers":[{"name":"main","image":"ghcr.io/org/api:1.2.3"}]}}}}'
  live Pod-api-1 '{"kind":"Pod","metadata":{"name":"api-1"},"spec":{"initContainers":[{"name":"wait","image":"busybox:1.35"}],"containers":[{"name":"main","image":"ghcr.io/org/api:1.2.2"}],"ephemeralContainers":[{"name":"debug","image":"debug-tools:latest"}]}}'
  run scan-images "test"
  [ "$status" -eq 0 ]
  [ "$(sorted test)" = "busybox:1.35
busybox:1.36
debug-tools:latest
ghcr.io/org/api:1.2.2
ghcr.io/org/api:1.2.3" ]
}

@test "scan-images takes a ReplicaSet's images only when nothing owns it" {
  live ReplicaSet-owned '{"kind":"ReplicaSet","metadata":{"name":"api-5d7f9c6b8","ownerReferences":[{"kind":"Deployment","name":"api"}]},"spec":{"template":{"spec":{"containers":[{"name":"main","image":"ghcr.io/org/api:on-its-way-out"}]}}}}'
  live ReplicaSet-alone '{"kind":"ReplicaSet","metadata":{"name":"standalone"},"spec":{"template":{"spec":{"containers":[{"name":"main","image":"ghcr.io/org/standalone:9"}]}}}}'
  run scan-images "test"
  [ "$status" -eq 0 ]
  [ "$(sorted test)" = "ghcr.io/org/standalone:9" ]
}

@test "scan-images deduplicates images in sorted output" {
  workload_running Deployment api nginx:1.25 nginx:1.25
  workload_running StatefulSet web nginx:1.25
  live Pod-api-1 '{"kind":"Pod","metadata":{"name":"api-1"},"spec":{"containers":[{"name":"main","image":"nginx:1.25"}]}}'
  run scan-images "test"
  [ "$status" -eq 0 ]
  [ "$(sorted test)" = "nginx:1.25" ]
  [ "$(wc -l < "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-test-unsorted")" -eq 4 ]
}

@test "scan-images finds no images in a namespace that runs nothing" {
  run scan-images "test"
  [ "$status" -eq 0 ]
  [ ! -s "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-test-sorted" ]
  [ ! -s "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-test-unsorted" ]
  grep -qF "Extracted 0 unique images" "${TEST_RUN_BASE}/work/container.log"
}

@test "scan-images carries on with no images, saying so in the log, when the cluster cannot be read" {
  mkdir -p "${TEST_RUN_BASE}/work/mock-k-cluster"
  touch "${TEST_RUN_BASE}/work/mock-k-cluster/namespace-fails"
  run scan-images "test"
  [ "$status" -eq 0 ]
  [ ! -s "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-test-sorted" ]
  grep -qF "Could not read what is running to scan its images: Error from server (Forbidden)" "${TEST_RUN_BASE}/work/container.log"
}

# notify-images-changed tests

@test "notify-images-changed reports no changes when files identical" {
  mkdir -p "${TEST_RUN_BASE}/work/baseline/oci-images"
  echo -e "nginx:1.25\nredis:7.0" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-sorted"
  echo -e "nginx:1.25\nredis:7.0" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-after-sorted"

  run notify-images-changed
  [ "$status" -eq 0 ]
  [[ "$output" == *"No OCI image changes"* ]]
  [[ "$output" == *"2 images"* ]]
}

@test "notify-images-changed reports added images" {
  mkdir -p "${TEST_RUN_BASE}/work/baseline/oci-images"
  echo -e "nginx:1.25" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-sorted"
  echo -e "nginx:1.25\nredis:7.0" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-after-sorted"

  run notify-images-changed
  [ "$status" -eq 0 ]
  [[ "$output" == *"image changes"* ]]
  [[ "$output" == *"+ redis:7.0"* ]]
}

@test "notify-images-changed reports removed images" {
  mkdir -p "${TEST_RUN_BASE}/work/baseline/oci-images"
  echo -e "nginx:1.25\nredis:7.0" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-sorted"
  echo -e "nginx:1.25" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-after-sorted"

  run notify-images-changed
  [ "$status" -eq 0 ]
  [[ "$output" == *"image changes"* ]]
  [[ "$output" == *"- redis:7.0"* ]]
}

@test "notify-images-changed groups by registry" {
  mkdir -p "${TEST_RUN_BASE}/work/baseline/oci-images"
  echo "" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-sorted"
  echo -e "docker.io/library/nginx:1.25\ngcr.io/project/app:v1" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-after-sorted"

  run notify-images-changed
  [ "$status" -eq 0 ]
  [[ "$output" == *"docker.io:"* ]]
  [[ "$output" == *"gcr.io:"* ]]
}

@test "notify-images-changed handles bare image names as docker.io" {
  mkdir -p "${TEST_RUN_BASE}/work/baseline/oci-images"
  echo "" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-before-sorted"
  echo "nginx:latest" > "${TEST_RUN_BASE}/work/baseline/oci-images/oci-images-after-sorted"

  run notify-images-changed
  [ "$status" -eq 0 ]
  [[ "$output" == *"docker.io:"* ]]
  [[ "$output" == *"nginx:latest"* ]]
}
