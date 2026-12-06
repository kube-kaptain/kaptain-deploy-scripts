#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for the validate-environment script.
# validate-environment checks required env vars are set.

load test_helper

setup() {
  setup_test_dirs
  install_mock_notify
  export DEPLOY_MODE="job"
  export ENVIRONMENT="run-test-env"
  export ENVIRONMENT_TYPE="env"
  export VERSION="v1.0.0"
  export TOKEN_DELIMITER_STYLE="shell"
  export TOKEN_NAME_STYLE="PascalCase"
  # Cleanup config is not an env-var contract: it ships as a document plus
  # the schema it was validated against, in one build-owned ConfigMap.
  write_cleanup_policy_configmap
}

teardown() {
  teardown_test_dirs
}

# Meta-envs are platform-wide rather than per-app: the type plus an ENVIRONMENT
# that carries a platform- segment. Tests needing a different name override
# ENVIRONMENT after calling this.
setup_meta_env() {
  export ENVIRONMENT_TYPE="meta-env"
  export ENVIRONMENT="run-platform-foo"
}

@test "validate-environment passes with all requirements met" {
  run validate-environment
  [ "$status" -eq 0 ]
  [[ "$output" == *"validation passed"* ]]
}

@test "validate-environment fails when DEPLOY_MODE is unset" {
  unset DEPLOY_MODE
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"DEPLOY_MODE must be set"* ]]
}

@test "validate-environment fails when DEPLOY_MODE is invalid" {
  export DEPLOY_MODE="invalid"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"DEPLOY_MODE must be 'deployment' or 'job'"* ]]
}

@test "validate-environment passes with DEPLOY_MODE=deployment" {
  export DEPLOY_MODE="deployment"
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment passes with DEPLOY_MODE=job" {
  export DEPLOY_MODE="job"
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment fails when ENVIRONMENT is unset" {
  unset ENVIRONMENT
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"ENVIRONMENT must be set"* ]]
}

@test "validate-environment fails when VERSION is unset" {
  unset VERSION
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"VERSION must be set"* ]]
}

@test "validate-environment fails when TOKEN_DELIMITER_STYLE is unset" {
  unset TOKEN_DELIMITER_STYLE
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"TOKEN_DELIMITER_STYLE must be set"* ]]
}

@test "validate-environment fails when TOKEN_NAME_STYLE is unset" {
  unset TOKEN_NAME_STYLE
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"TOKEN_NAME_STYLE must be set"* ]]
}

@test "validate-environment fails when ENVIRONMENT_TYPE is unset" {
  unset ENVIRONMENT_TYPE
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"ENVIRONMENT_TYPE must be set"* ]]
}

@test "validate-environment fails when ENVIRONMENT_TYPE is invalid" {
  export ENVIRONMENT_TYPE="bogus"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"ENVIRONMENT_TYPE must be 'env' or 'meta-env'"* ]]
}

@test "validate-environment passes for env with single segment" {
  export ENVIRONMENT_TYPE="env"
  export ENVIRONMENT="run-foo"
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment passes for env with multiple segments" {
  export ENVIRONMENT_TYPE="env"
  export ENVIRONMENT="run-foo-bar-baz"
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment fails for env when ENVIRONMENT starts with run-platform-" {
  export ENVIRONMENT_TYPE="env"
  export ENVIRONMENT="run-platform-foo"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"must not start with 'run-platform-'"* ]]
}

@test "validate-environment fails for env when ENVIRONMENT is bare run-platform" {
  export ENVIRONMENT_TYPE="env"
  export ENVIRONMENT="run-platform"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"must not start with 'run-platform-'"* ]]
}

@test "validate-environment fails for env when ENVIRONMENT lacks run- prefix" {
  export ENVIRONMENT_TYPE="env"
  export ENVIRONMENT="foo"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"must match 'run-<name>"* ]]
}

@test "validate-environment fails for env when ENVIRONMENT is bare run-" {
  export ENVIRONMENT_TYPE="env"
  export ENVIRONMENT="run-"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"must match 'run-<name>"* ]]
}

@test "validate-environment passes for meta-env with single segment" {
  setup_meta_env
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment passes for meta-env with multiple segments" {
  setup_meta_env
  export ENVIRONMENT="run-platform-foo-bar-baz"
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment fails for meta-env when ENVIRONMENT lacks platform- segment" {
  setup_meta_env
  export ENVIRONMENT="run-foo"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"must match 'run-platform-<name>"* ]]
}

@test "validate-environment fails for meta-env when ENVIRONMENT is bare run-platform-" {
  setup_meta_env
  export ENVIRONMENT="run-platform-"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"must match 'run-platform-<name>"* ]]
}

@test "validate-environment counts multiple failures" {
  unset DEPLOY_MODE
  unset ENVIRONMENT
  unset ENVIRONMENT_TYPE
  unset VERSION
  unset TOKEN_DELIMITER_STYLE
  unset TOKEN_NAME_STYLE
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"errors"* ]]
}

# =============================================================================
# Cleanup policy ConfigMap - presence only
#
# The document is a schema-validated input: the build refuses to package one
# that does not validate, so the deploy asserts it is THERE, not that it is
# correct. validate-container does the value checking, with jv.
# =============================================================================

@test "validate-environment fails when the manifests directory is missing" {
  rm -rf "${RUN_BASE_PATH}/manifests"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"Manifests directory not found"* ]]
}

@test "validate-environment fails when the cleanup policy ConfigMap is missing" {
  rm -f "${RUN_BASE_PATH}/manifests/kaptain-environment-cleanup-policy.yaml"
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"Cleanup policy ConfigMap not found"* ]]
}

@test "validate-environment fails when the document key is missing" {
  cat > "${RUN_BASE_PATH}/manifests/kaptain-environment-cleanup-policy.yaml" <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: run-test-env-cleanup-policy
data:
  kaptainpm-schema.json: "{}"
EOF
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"no 'cleanup-policy.yaml' data key"* ]]
}

@test "validate-environment fails when the schema key is missing" {
  cat > "${RUN_BASE_PATH}/manifests/kaptain-environment-cleanup-policy.yaml" <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: run-test-env-cleanup-policy
data:
  cleanup-policy.yaml: |
    apiVersion: kaptain.org/1.27
    kind: kubernetes-run-environment
EOF
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"no 'kaptainpm-schema.json' data key"* ]]
}

@test "validate-environment fails when the document key is empty" {
  cat > "${RUN_BASE_PATH}/manifests/kaptain-environment-cleanup-policy.yaml" <<'EOF'
apiVersion: v1
kind: ConfigMap
metadata:
  name: run-test-env-cleanup-policy
data:
  cleanup-policy.yaml: ""
  kaptainpm-schema.json: "{}"
EOF
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"key 'cleanup-policy.yaml' is empty"* ]]
}

@test "validate-environment passes with a document carrying no cleanUp block" {
  write_cleanup_policy_configmap "apiVersion: kaptain.org/1.28
kind: kubernetes-run-environment
spec:
  main:
    environment: {}"
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment passes with the fully configured fixture document" {
  write_cleanup_policy_configmap
  run validate-environment
  [ "$status" -eq 0 ]
}

@test "validate-environment does not police values - a bad one still passes" {
  write_cleanup_policy_configmap "apiVersion: kaptain.org/1.28
kind: kubernetes-run-environment
spec:
  main:
    environment:
      cleanUp:
        policy: sometimes"
  run validate-environment
  [ "$status" -eq 0 ]
}

# DEPLOY_VERSION_FINISHED_REDEPLOY is not required, and only true or false when set

@test "validate-environment passes with DEPLOY_VERSION_FINISHED_REDEPLOY true or false" {
  local value
  for value in true false; do
    export DEPLOY_VERSION_FINISHED_REDEPLOY="${value}"
    run validate-environment
    [ "$status" -eq 0 ]
  done
}

@test "validate-environment fails when DEPLOY_VERSION_FINISHED_REDEPLOY is set to anything else" {
  local value
  for value in maybe TRUE False yes 1; do
    export DEPLOY_VERSION_FINISHED_REDEPLOY="${value}"
    run validate-environment
    [ "$status" -eq 44 ]
    [[ "$output" == *"DEPLOY_VERSION_FINISHED_REDEPLOY must be true or false when it is set, got '${value}'"* ]]
  done
}

# =============================================================================
# TZ and LC_ALL - the base image sets them. That they are set is checked here.
# What they are set to is checked by validate-container, where a manifest could
# have changed them.
# =============================================================================

@test "validate-environment fails when TZ is not set" {
  unset TZ
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"TZ must be 'UTC' and is not set - use a base image that sets it"* ]]
}

@test "validate-environment fails when LC_ALL is not set" {
  unset LC_ALL
  run validate-environment
  [ "$status" -eq 44 ]
  [[ "$output" == *"LC_ALL must be 'C.UTF-8' and is not set - use a base image that sets it"* ]]
}

@test "validate-environment leaves what TZ and LC_ALL are set to for validate-container" {
  export TZ="Pacific/Auckland"
  export LC_ALL="C"
  run validate-environment
  [ "$status" -eq 0 ]
  [[ "$output" == *"validation passed"* ]]
}

# =============================================================================
# Variables that change how bash runs every script - refused when they are in
# the environment at all, by the rule in lib/refused-variables.bash.
#
# Only when the build runs this against the image it has made, which it says
# with --notify-echo-only: there, only the image can have set one. In a deploy
# a manifest can have too, and validate-container applies the rule instead.
#
# Each is given to the script alone with env, never exported here: exported,
# it would change how bats itself runs.
# =============================================================================

@test "validate-environment refuses BASH_ENV when the build runs it" {
  : > "${TEST_RUN_BASE}/bash-env"
  run env BASH_ENV="${TEST_RUN_BASE}/bash-env" validate-environment --notify-echo-only
  [ "$status" -eq 44 ]
  [[ "$output" == *"BASH_ENV is set to '${TEST_RUN_BASE}/bash-env' - bash would run that file at the start of every script"* ]]
  [[ "$output" == *"failed with 1 error"* ]]
}

@test "validate-environment refuses POSIXLY_CORRECT when the build runs it, set to nothing as much as to something" {
  local value
  for value in "" 1; do
    run env POSIXLY_CORRECT="${value}" validate-environment --notify-echo-only
    [ "$status" -eq 44 ]
    [[ "$output" == *"POSIXLY_CORRECT is set - bash and the GNU tools behave differently with it, and the scripts are not written for that"* ]]
    [[ "$output" == *"failed with 1 error"* ]]
  done
}

@test "validate-environment refuses SHELLOPTS in the environment when the build runs it" {
  run env SHELLOPTS=hashall validate-environment --notify-echo-only
  [ "$status" -eq 44 ]
  [[ "$output" == *"SHELLOPTS is in the environment - every script would start with the shell options it names, and xtrace among them would write secrets to the log"* ]]
  [[ "$output" == *"failed with 1 error"* ]]
}

@test "validate-environment refuses BASHOPTS in the environment when the build runs it" {
  run env BASHOPTS=cmdhist validate-environment --notify-echo-only
  [ "$status" -eq 44 ]
  [[ "$output" == *"BASHOPTS is in the environment - every script would start with the shell options it names"* ]]
  [[ "$output" == *"failed with 1 error"* ]]
}

@test "validate-environment leaves those variables to validate-container in a deploy" {
  : > "${TEST_RUN_BASE}/bash-env"
  run env BASH_ENV="${TEST_RUN_BASE}/bash-env" POSIXLY_CORRECT= SHELLOPTS=hashall BASHOPTS=cmdhist validate-environment
  [ "$status" -eq 0 ]
  [[ "$output" == *"validation passed"* ]]
}
