#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for complete-key-rotation: run by hand in a run-platform pod whose
# deploy failed on the old key, it takes the new key, builds the
# run-platform's own manifests with it and applies them.
#
# The steps that build the manifests are the real ones. The apply is
# reapply-self-if-changed, which has tests of its own and is mocked here.

load test_helper

SELF_NAME="run-platform-test"

setup() {
  setup_test_dirs
  install_mock_notify
  install_mock_reapply_self "stand-down"
  export ENVIRONMENT="${SELF_NAME}"
  export ENVIRONMENT_TYPE="meta-env"
  export VERSION="v1.0.0"
  export DEPLOY_MODE="deployment"
  export TOKEN_DELIMITER_STYLE="shell"
  export TOKEN_NAME_STYLE="PascalCase"
  MANIFESTS="${TEST_RUN_BASE}/manifests"
  WORK="${TEST_RUN_BASE}/work"
  APPLIED="${WORK}/self-as-applied"

  # The key the image's secrets are encrypted with: the new one
  NEW_KEY="$(<"${FIXTURES_DIR}/secrets/environmentPassphrase")"
  cp "${FIXTURES_DIR}/secrets/"*.sha256.aes256 "${TEST_RUN_BASE}/secrets/"
  # The image holds its own passphrase too, encrypted like the rest
  encrypt_secret "EnvironmentPassphrase" "${NEW_KEY}"

  # What the pod has mounted: the old key, which decrypts none of it
  printf 'the-old-key-that-no-longer-works' > "${TEST_MOUNT_BASE}/secret/environmentPassphrase"

  # The run-platform's own set, its Secret carrying the passphrase
  mkdir -p "${MANIFESTS}/${SELF_NAME}"
  cp "${FIXTURES_DIR}/manifests/configmap.yaml" "${MANIFESTS}/${SELF_NAME}/"
  write_own_secret_template "my-app-secret"
  # A child's set, which is none of this script's business
  mkdir -p "${MANIFESTS}/run-env-child"
  cp "${FIXTURES_DIR}/manifests/deployment.yaml" "${MANIFESTS}/run-env-child/"
}

teardown() {
  teardown_test_dirs
}

# Encrypt a value into the image's secrets the way the fixtures are, with the
# new key unless another is given
#   encrypt_secret <token name> <value> [key]
encrypt_secret() {
  local name="$1"
  local value="$2"
  local key="${3:-${NEW_KEY}}"
  printf '%s' "${value}" > "${TEST_RUN_BASE}/plain"
  openssl enc -md sha256 -pbkdf2 -iter 10000 -aes-256-cbc -base64 \
    -in "${TEST_RUN_BASE}/plain" -out "${TEST_RUN_BASE}/secrets/${name}.sha256.aes256" -k "${key}"
  rm "${TEST_RUN_BASE}/plain"
}

write_own_secret_template() {
  local name="$1"
  cat > "${MANIFESTS}/${SELF_NAME}/secret.template.yaml" << YAML
apiVersion: v1
kind: Secret
metadata:
  name: ${name}
type: Opaque
stringData:
  environmentPassphrase: "\${EnvironmentPassphrase}"
  db-password: "\${DbPassword}"
YAML
}

# reapply-self-if-changed, standing in: it keeps a copy of the own set it was
# asked to apply, leaves the outcome given, and exits as told
install_mock_reapply_self() {
  local outcome="$1"
  local exit_code="${2:-0}"
  cat > "${TEST_MOCK_BIN}/reapply-self-if-changed" << MOCK
#!/usr/bin/env bash
cp -R "\${RUN_BASE_PATH}/work/self" "\${RUN_BASE_PATH}/work/self-as-applied"
echo "${outcome}" > "\${RUN_BASE_PATH}/work/self-outcome"
exit ${exit_code}
MOCK
  chmod +x "${TEST_MOCK_BIN}/reapply-self-if-changed"
}

# Building and applying

@test "complete-key-rotation builds our own manifests with the key entered and applies them" {
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  [ -f "${APPLIED}/configmap.yaml" ]
  [ -f "${APPLIED}/secret.yaml" ]
  [ ! -e "${APPLIED}/secret.template.yaml" ]
  [ "$(yq '.stringData.environmentPassphrase' "${APPLIED}/secret.yaml")" = "${NEW_KEY}" ]
  [ "$(yq '.stringData.db-password' "${APPLIED}/secret.yaml")" = "super-secret-db-pass-123" ]
}

@test "complete-key-rotation applies only our own set" {
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  [ "$(find "${APPLIED}" -type f | wc -l)" -eq 2 ]
}

@test "complete-key-rotation leaves the key the pod has mounted as it was" {
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  [ "$(<"${TEST_MOUNT_BASE}/secret/environmentPassphrase")" = "the-old-key-that-no-longer-works" ]
}

@test "complete-key-rotation shows a star for each character of the key and never the key" {
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  local stars
  stars=$(printf '%*s' "${#NEW_KEY}" '' | tr ' ' '*')
  [[ "$output" == *"${stars}"* ]]
  [[ "$output" != *"${stars}*"* ]]
  [[ "$output" != *"${NEW_KEY}"* ]]
}

@test "complete-key-rotation takes a character back for a backspace" {
  run complete-key-rotation <<< "${NEW_KEY}xy"$'\x7f\x7f'
  [ "$status" -eq 0 ]
  [ "$(yq '.stringData.environmentPassphrase' "${APPLIED}/secret.yaml")" = "${NEW_KEY}" ]
}

@test "complete-key-rotation on a terminal shows stars as the key goes in, never the key, and leaves the terminal as it found it" {
  # script gives it a terminal to read from. Not in every image.
  command -v script > /dev/null || skip "no script command to make a terminal with"
  # The key goes in once the prompt is up, as it would by hand. Then the
  # terminal's settings are asked for again, to compare with those before.
  run bash -c '(sleep 3; printf "%s\n" "$1") | script -qec "stty -g; complete-key-rotation; echo status=\$?; stty -g" /dev/null' -- "${NEW_KEY}"
  [[ "$output" == *"status=0"* ]]
  [[ "$output" != *"${NEW_KEY}"* ]]
  local stars
  stars=$(printf '%*s' "${#NEW_KEY}" '' | tr ' ' '*')
  [[ "$output" == *"Enter new key: ${stars}"* ]]
  [ "$(yq '.stringData.environmentPassphrase' "${APPLIED}/secret.yaml")" = "${NEW_KEY}" ]
  local settings
  settings=$(grep -E '^[0-9a-f]+(:[0-9a-f]+)+$' <<< "${output//$'\r'/}")
  [ "$(wc -l <<< "${settings}")" -eq 2 ]
  [ "$(head -n 1 <<< "${settings}")" = "$(tail -n 1 <<< "${settings}")" ]
}

@test "complete-key-rotation takes a key pasted with a carriage return on its end" {
  run complete-key-rotation <<< "${NEW_KEY}"$'\r'
  [ "$status" -eq 0 ]
  [ "$(yq '.stringData.environmentPassphrase' "${APPLIED}/secret.yaml")" = "${NEW_KEY}" ]
}

@test "complete-key-rotation gives a Secret marked for it its checksum name, as a deploy would" {
  write_own_secret_template "my-app-secret-checksum"
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  [[ "$(yq '.metadata.name' "${APPLIED}/secret.yaml")" =~ ^my-app-[a-z2-7]{5}$ ]]
}

@test "complete-key-rotation clears what the failed deploy left behind before it builds" {
  mkdir -p "${WORK}/manifests/${SELF_NAME}" "${WORK}/decrypted" "${WORK}/self" "${WORK}/seed/run-env-old" "${WORK}/stages/deploy" "${WORK}/child-role-binding/run-env-old"
  echo "kind: ConfigMap" > "${WORK}/manifests/${SELF_NAME}/configmap-left-behind.yaml"
  echo "half a value" > "${WORK}/decrypted/LeftBehind"
  echo "kind: ConfigMap" > "${WORK}/self/configmap-left-behind.yaml"
  echo "stand-down" > "${WORK}/self-outcome"

  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  [ ! -e "${APPLIED}/configmap-left-behind.yaml" ]
  [ ! -e "${WORK}/manifests/${SELF_NAME}/configmap-left-behind.yaml" ]
  [ ! -e "${WORK}/decrypted/LeftBehind" ]
  [ ! -e "${WORK}/seed/run-env-old" ]
  [ ! -e "${WORK}/child-role-binding/run-env-old" ]
  [ "$(find "${APPLIED}" -type f | wc -l)" -eq 2 ]
}

@test "complete-key-rotation works in a pod where no deploy has run" {
  # The work dir as the image has it: there, and empty
  rm -rf "${WORK}"
  mkdir "${WORK}"
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  [ -f "${APPLIED}/secret.yaml" ]
}

# What it says afterwards

@test "complete-key-rotation says the pod is being replaced when the apply changed what runs it" {
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  grep -qxF "LOG: Our own manifests are applied. Kubernetes replaces this pod, and the new one deploys with the new key." "${WORK}/container.log"
}

@test "complete-key-rotation says a new Job is deploying when the apply handed over to one" {
  install_mock_reapply_self "handed-over"
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  grep -qxF "LOG: Our own manifests are applied, and the new Job deploys with the new key. This pod is done with." "${WORK}/container.log"
}

@test "complete-key-rotation says nothing restarts when nothing that runs the pod changed" {
  install_mock_reapply_self "continue"
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 0 ]
  grep -qxF "LOG: Nothing that runs this pod changed, so nothing restarts it and no deploy follows. Start one by hand if one is needed." "${WORK}/container.log"
}

@test "complete-key-rotation fails with the apply's own exit code when the apply fails" {
  install_mock_reapply_self "" 56
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 56 ]
}

# Refusing

@test "complete-key-rotation fails on a key that decrypts nothing, applying nothing" {
  run complete-key-rotation <<< "not-the-key-either"
  [ "$status" -eq 49 ]
  [[ "$output" == *"files failed to decrypt"* ]]
  [ ! -e "${APPLIED}" ]
}

@test "complete-key-rotation fails when no key is entered, touching nothing" {
  mkdir -p "${WORK}/manifests"
  echo "kind: ConfigMap" > "${WORK}/manifests/configmap-left-behind.yaml"

  run complete-key-rotation <<< ""
  [ "$status" -eq 70 ]
  grep -qxF "ERROR: No key entered" "${WORK}/notifications.log"
  [ -f "${WORK}/manifests/configmap-left-behind.yaml" ]
  [ ! -e "${APPLIED}" ]
}

@test "complete-key-rotation fails when the passphrase the image gives its own Secret is not the key entered, applying nothing" {
  encrypt_secret "EnvironmentPassphrase" "some-other-passphrase"

  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 70 ]
  grep -qxF "ERROR: The environmentPassphrase this image gives its own Secret (${SELF_NAME}/secret.yaml) is not the key entered, so a pod started from it would fail to decrypt the same way - nothing applied" "${WORK}/notifications.log"
  [ ! -e "${APPLIED}" ]
  [[ "$output" != *"some-other-passphrase"* ]]
}

@test "complete-key-rotation fails when no Secret of our own carries the passphrase, applying nothing" {
  cat > "${MANIFESTS}/${SELF_NAME}/secret.template.yaml" << 'YAML'
apiVersion: v1
kind: Secret
metadata:
  name: my-app-secret
type: Opaque
stringData:
  db-password: "${DbPassword}"
YAML

  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 70 ]
  grep -qxF "ERROR: No Secret in our own manifests carries environmentPassphrase, so a pod started from them would have no key - nothing applied" "${WORK}/notifications.log"
  [ ! -e "${APPLIED}" ]
}

@test "complete-key-rotation fails as an internal error on an environment, before asking for anything" {
  export ENVIRONMENT_TYPE="env"
  run complete-key-rotation <<< "${NEW_KEY}"
  [ "$status" -eq 42 ]
  [[ "$output" == *"Only a run-platform (meta-env) completes a key rotation this way, this is env"* ]]
  [[ "$output" != *"*"* ]]
  [ ! -e "${APPLIED}" ]
}
