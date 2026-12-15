#!/usr/bin/env bats
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Tests for checksum-secrets: the deploy giving each Secret marked for it its
# checksum name, once assemble-secrets has made a finished document of it.

load test_helper

setup() {
  setup_test_dirs
  install_mock_notify
  tree="${TEST_RUN_BASE}/work/manifests"
  mkdir -p "${tree}"
  audit_log="${TEST_RUN_BASE}/work/audit/checksum-secrets/checksum-secrets.log"
  # The dir a build puts its content data ConfigMaps in
  content_data="${tree}/kaptain-environment-content-data"
  # Set in the image by the build
  export RESOURCE_CHECKSUM_LENGTH=5
}

teardown() {
  teardown_test_dirs
}

# A finished Secret, as assemble-secrets leaves one
#   write_secret <file> <name> [password]
write_secret() {
  local file="$1"
  local name="$2"
  local password="${3:-super-secret-db-pass-123}"
  mkdir -p "$(dirname "${file}")"
  cat > "${file}" << YAML
apiVersion: v1
kind: Secret
metadata:
  name: ${name}
type: Opaque
stringData:
  db-password: "${password}"
YAML
}

# A Deployment that reads a Secret two ways: into its environment, and as a
# volume
#   write_deployment_using <file> <secret name>
write_deployment_using() {
  local file="$1"
  local secret="$2"
  mkdir -p "$(dirname "${file}")"
  cat > "${file}" << YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: my-app
spec:
  selector:
    matchLabels:
      app: my-app
  template:
    metadata:
      labels:
        app: my-app
    spec:
      containers:
        - name: my-app
          image: ghcr.io/example/my-app:1.0.0
          envFrom:
            - secretRef:
                name: ${secret}
          volumeMounts:
            - name: secrets
              mountPath: /secrets
      volumes:
        - name: secrets
          secret:
            secretName: ${secret}
YAML
}

name_in() {
  yq '.metadata.name' "$1"
}

# The content data as a build leaves it when the deploy is to name its parts:
# the index, and one part that lists a Secret
#   write_content_data <dir> <the Secret's name as the part lists it>
write_content_data() {
  local dir="$1"
  local secret="$2"
  mkdir -p "${dir}"
  cat > "${dir}/kaptain-environment-content-data.yaml" << 'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: kaptain-environment-content-data
  namespace: my-env
  labels:
    kaptain.org/role: "kaptain-environment-content-data"
data:
  content-data.yaml: |
    apiVersion: kaptain.org/environment-content-data-index/1.1
    kind: environment
    name: my-env
    version: "1.0.0"
    parts:
      - kaptain-environment-content-data-1-configmap-checksum
YAML
  cat > "${dir}/kaptain-environment-content-data-1.yaml" << YAML
apiVersion: v1
kind: ConfigMap
metadata:
  name: kaptain-environment-content-data-1-configmap-checksum
  namespace: my-env
  labels:
    kaptain.org/role: "kaptain-environment-content-data-part"
immutable: true
data:
  content-data.yaml: |
    apiVersion: kaptain.org/environment-content-data-part/1.1
    part: 1
    children:
      - name: my-app
        kind: app
        resources:
          - kind: Secret
            name: ${secret}
            sourcePath: my-app/secret.template.yaml
YAML
}

# The names the index lists its parts under
parts_in_index() {
  yq '.data."content-data.yaml"' "$1/kaptain-environment-content-data.yaml" | yq '.parts[]'
}

# Nothing to do

@test "checksum-secrets does nothing when no Secret is marked, as after a build that named them itself" {
  write_secret "${tree}/secret.yaml" "my-app-x2y5z"
  write_deployment_using "${tree}/deployment.yaml" "my-app-x2y5z"
  cp -R "${tree}" "${TEST_RUN_BASE}/before"

  run checksum-secrets
  [ "$status" -eq 0 ]
  diff -r "${TEST_RUN_BASE}/before" "${tree}"
  grep -qF "No Secrets are waiting for a checksum name - nothing to do" "${TEST_RUN_BASE}/work/container.log"
}

@test "checksum-secrets does nothing in an empty tree" {
  run checksum-secrets
  [ "$status" -eq 0 ]
}

# The usual case is a tree with nothing marked in it, and that has to be found
# out without reading every file by itself

# A yq that writes down each time it is run, then is the real one
count_runs_of_yq() {
  local real
  real="$(command -v yq)"
  cat > "${TEST_MOCK_BIN}/yq" << MOCK
#!/usr/bin/env bash
echo "yq" >> "\${RUN_BASE_PATH}/work/yq-runs.log"
exec "${real}" "\$@"
MOCK
  chmod +x "${TEST_MOCK_BIN}/yq"
}

@test "checksum-secrets reads the whole tree once, not a file at a time, to find that nothing is marked" {
  local number
  for number in 1 2 3 4 5 6; do
    write_secret "${tree}/set-${number}/secret.yaml" "my-app-${number}-x2y5z"
    write_deployment_using "${tree}/set-${number}/deployment.yaml" "my-app-${number}-x2y5z"
  done
  count_runs_of_yq
  run checksum-secrets
  [ "$status" -eq 0 ]
  [ "$(wc -l < "${TEST_RUN_BASE}/work/yq-runs.log")" -eq 1 ]
  grep -qF "No Secrets are waiting for a checksum name - nothing to do" "${TEST_RUN_BASE}/work/container.log"
}

@test "checksum-secrets still finds the one marked Secret among many files that are not" {
  local number
  for number in 1 2 3 4 5 6; do
    write_secret "${tree}/set-${number}/secret.yaml" "my-app-${number}-x2y5z"
  done
  write_secret "${tree}/set-4/secret-late.yaml" "my-app-late-secret-checksum"
  run checksum-secrets
  [ "$status" -eq 0 ]
  [[ "$(name_in "${tree}/set-4/secret-late.yaml")" =~ ^my-app-late-[a-z2-7]{5}$ ]]
}

@test "checksum-secrets still fails on another kind's marker among many files that carry none" {
  local number
  for number in 1 2 3; do
    write_secret "${tree}/set-${number}/secret.yaml" "my-app-${number}-x2y5z"
  done
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: my-app-configmap-checksum\n' > "${tree}/set-2/configmap.yaml"
  run checksum-secrets
  [ "$status" -eq 69 ]
  grep -qxF "  set-2/configmap.yaml: ConfigMap my-app-configmap-checksum" "${TEST_RUN_BASE}/work/notifications.log"
}

@test "checksum-secrets finds a marked Secret in a dot dir, which the library reads too" {
  write_secret "${tree}/.hidden/secret.yaml" "my-app-secret-checksum"
  write_secret "${tree}/secret-plain.yaml" "my-app-x2y5z"
  run checksum-secrets
  [ "$status" -eq 0 ]
  [[ "$(name_in "${tree}/.hidden/secret.yaml")" =~ ^my-app-[a-z2-7]{5}$ ]]
}

@test "checksum-secrets falls back to reading a file at a time when the tree cannot be read in one go, and still finds nothing marked" {
  write_secret "${tree}/secret.yaml" "my-app-x2y5z"
  # Not YAML at all: the one read of everything fails on it
  printf 'kind: [unclosed\n  - : :\n\t' > "${tree}/kind-only-inside-unreadable.yaml"
  run checksum-secrets
  [ "$status" -eq 0 ]
  grep -qF "No Secrets are waiting for a checksum name - nothing to do" "${TEST_RUN_BASE}/work/container.log"
}

# Naming

@test "checksum-secrets replaces the marker in a Secret's name with a hash of the length the build set" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"

  run checksum-secrets
  [ "$status" -eq 0 ]
  [[ "$(name_in "${tree}/secret.yaml")" =~ ^my-app-[a-z2-7]{5}$ ]]

  export RESOURCE_CHECKSUM_LENGTH=8
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"
  run checksum-secrets
  [ "$status" -eq 0 ]
  [[ "$(name_in "${tree}/secret.yaml")" =~ ^my-app-[a-z2-7]{8}$ ]]
}

@test "checksum-secrets cuts the hash to 5 characters when the build set no length" {
  unset RESOURCE_CHECKSUM_LENGTH
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"

  run checksum-secrets
  [ "$status" -eq 0 ]
  [[ "$(name_in "${tree}/secret.yaml")" =~ ^my-app-[a-z2-7]{5}$ ]]
}

@test "checksum-secrets hashes the finished document, values and all" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"
  # What the imported library hashes: the document as yq writes it out
  yq 'select(di == 0)' "${tree}/secret.yaml" > "${TEST_RUN_BASE}/document"
  # shellcheck source=src/scripts/lib/hash-base32.sh
  source "${SCRIPTS_DIR}/lib/hash-base32.sh"
  local expected
  expected="my-app-$(hash_base32 "${TEST_RUN_BASE}/document" 5)"

  run checksum-secrets
  [ "$status" -eq 0 ]
  [ "$(name_in "${tree}/secret.yaml")" = "${expected}" ]
}

@test "checksum-secrets gives the same values the same name, and changed values a new one" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum" "first-password"
  checksum-secrets
  local first
  first=$(name_in "${tree}/secret.yaml")

  write_secret "${tree}/secret.yaml" "my-app-secret-checksum" "first-password"
  checksum-secrets
  [ "$(name_in "${tree}/secret.yaml")" = "${first}" ]

  write_secret "${tree}/secret.yaml" "my-app-secret-checksum" "second-password"
  checksum-secrets
  [ "$(name_in "${tree}/secret.yaml")" != "${first}" ]
}

@test "checksum-secrets leaves the values of a Secret it names as they were" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"

  run checksum-secrets
  [ "$status" -eq 0 ]
  [ "$(yq '.stringData.db-password' "${tree}/secret.yaml")" = "super-secret-db-pass-123" ]
}

@test "checksum-secrets names every marked Secret, each for its own document" {
  write_secret "${tree}/secret-database.yaml" "my-app-database-secret-checksum" "database-password"
  write_secret "${tree}/secret-broker.yaml" "my-app-broker-secret-checksum" "broker-password"

  run checksum-secrets
  [ "$status" -eq 0 ]
  local database broker
  database=$(name_in "${tree}/secret-database.yaml")
  broker=$(name_in "${tree}/secret-broker.yaml")
  [[ "${database}" =~ ^my-app-database-[a-z2-7]{5}$ ]]
  [[ "${broker}" =~ ^my-app-broker-[a-z2-7]{5}$ ]]
  [ "${database#my-app-database-}" != "${broker#my-app-broker-}" ]
  grep -qF "Gave 2 Secret(s) their checksum names: 2 reference(s) updated across 2 file(s)" "${TEST_RUN_BASE}/work/container.log"
}

# What refers to it

@test "checksum-secrets rewrites every reference to a Secret it names, wherever in the tree it is" {
  write_secret "${tree}/run-child/secret.yaml" "my-app-secret-checksum"
  write_deployment_using "${tree}/run-child/deployment.yaml" "my-app-secret-checksum"
  write_deployment_using "${tree}/run-child/jobs/deployment-worker.yaml" "my-app-secret-checksum"

  run checksum-secrets
  [ "$status" -eq 0 ]
  local named
  named=$(name_in "${tree}/run-child/secret.yaml")
  [[ "${named}" =~ ^my-app-[a-z2-7]{5}$ ]]

  local file
  for file in "${tree}/run-child/deployment.yaml" "${tree}/run-child/jobs/deployment-worker.yaml"; do
    [ "$(yq '.spec.template.spec.containers[0].envFrom[0].secretRef.name' "${file}")" = "${named}" ]
    [ "$(yq '.spec.template.spec.volumes[0].secret.secretName' "${file}")" = "${named}" ]
  done
  run grep -rF "my-app-secret-checksum" "${tree}"
  [ "$status" -eq 1 ]
  grep -qF "Gave 1 Secret(s) their checksum names: 5 reference(s) updated across 3 file(s)" "${TEST_RUN_BASE}/work/container.log"
}

@test "checksum-secrets leaves a longer name that only contains the marked one alone" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"
  cat > "${tree}/configmap.yaml" << 'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: my-app-settings
data:
  theirs: other-my-app-secret-checksum
  dotted: other.my-app-secret-checksum
  ours: my-app-secret-checksum
YAML

  run checksum-secrets
  [ "$status" -eq 0 ]
  [ "$(yq '.data.theirs' "${tree}/configmap.yaml")" = "other-my-app-secret-checksum" ]
  [ "$(yq '.data.dotted' "${tree}/configmap.yaml")" = "other.my-app-secret-checksum" ]
  [ "$(yq '.data.ours' "${tree}/configmap.yaml")" = "$(name_in "${tree}/secret.yaml")" ]
}

@test "checksum-secrets leaves a Secret whose name only ends in -checksum alone" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"
  write_secret "${tree}/secret-nightly.yaml" "nightly-checksum"

  run checksum-secrets
  [ "$status" -eq 0 ]
  [ "$(name_in "${tree}/secret-nightly.yaml")" = "nightly-checksum" ]
  [[ "$(name_in "${tree}/secret.yaml")" =~ ^my-app-[a-z2-7]{5}$ ]]
}

@test "checksum-secrets keeps what the naming said, for looking at afterwards" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"
  # The real log, so that what the library says lands where it would in a deploy
  rm "${TEST_MOCK_BIN}/log"

  run checksum-secrets
  [ "$status" -eq 0 ]
  local named
  named=$(name_in "${tree}/secret.yaml")
  grep -qF "my-app-secret-checksum -> ${named}" "${audit_log}"
  [[ "$output" == *"my-app-secret-checksum -> ${named}"* ]]
  # Names and files, never what a Secret holds
  run grep -F "super-secret-db-pass-123" "${audit_log}"
  [ "$status" -eq 1 ]
}

# Refusing

@test "checksum-secrets fails on a checksum length the library refuses, pointing at what it said" {
  export RESOURCE_CHECKSUM_LENGTH=60
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"
  cp -R "${tree}" "${TEST_RUN_BASE}/before"

  run checksum-secrets
  [ "$status" -eq 69 ]
  grep -qxF "ERROR: Could not give the Secrets their checksum names - inspect ${audit_log}" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qF "RESOURCE_CHECKSUM_LENGTH=60 exceeds 52" "${audit_log}"
  [[ "$output" == *"RESOURCE_CHECKSUM_LENGTH=60 exceeds 52"* ]]
  diff -r "${TEST_RUN_BASE}/before" "${tree}"
}

@test "checksum-secrets fails when any other kind still carries its marker, naming each, and names no Secret" {
  write_secret "${tree}/secret.yaml" "my-app-secret-checksum"
  cat > "${tree}/configmap.yaml" << 'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: my-app-configmap-checksum
data:
  colour: blue
YAML
  mkdir -p "${tree}/jobs"
  cat > "${tree}/jobs/job-migrate.yaml" << 'YAML'
apiVersion: batch/v1
kind: Job
metadata:
  name: my-app-migrate-job-checksum
YAML
  cp -R "${tree}" "${TEST_RUN_BASE}/before"

  run checksum-secrets
  [ "$status" -eq 69 ]
  grep -qxF "ERROR: Only Secrets and the content data parts get their checksum names at deploy time. These still carry a checksum marker that the build should have replaced:" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qxF "  configmap.yaml: ConfigMap my-app-configmap-checksum" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qxF "  jobs/job-migrate.yaml: Job my-app-migrate-job-checksum" "${TEST_RUN_BASE}/work/notifications.log"
  run grep -F "secret.yaml" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
  diff -r "${TEST_RUN_BASE}/before" "${tree}"
}

@test "checksum-secrets fails on another kind's marker even when no Secret is marked" {
  cat > "${tree}/configmap.yaml" << 'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: my-app-configmap-checksum
YAML

  run checksum-secrets
  [ "$status" -eq 69 ]
  grep -qxF "  configmap.yaml: ConfigMap my-app-configmap-checksum" "${TEST_RUN_BASE}/work/notifications.log"
}

# The content data parts

@test "checksum-secrets names a content data part after the Secret it lists, with the Secret's name in it, and the index lists the part by its name" {
  write_secret "${tree}/my-app/secret.yaml" "my-app-secret-checksum"
  write_content_data "${content_data}" "my-app-secret-checksum"

  run checksum-secrets
  [ "$status" -eq 0 ]

  local secret part
  secret=$(name_in "${tree}/my-app/secret.yaml")
  part=$(name_in "${content_data}/kaptain-environment-content-data-1.yaml")
  [[ "${secret}" =~ ^my-app-[a-z2-7]{5}$ ]]
  [[ "${part}" =~ ^kaptain-environment-content-data-1-[a-z2-7]{5}$ ]]
  # The part lists the Secret by the name it now has, and is as it was besides
  grep -qxF "            name: ${secret}" "${content_data}/kaptain-environment-content-data-1.yaml"
  [ "$(yq '.immutable' "${content_data}/kaptain-environment-content-data-1.yaml")" = "true" ]
  # The index, which is named for nothing, lists the part by its name
  [ "$(name_in "${content_data}/kaptain-environment-content-data.yaml")" = "kaptain-environment-content-data" ]
  [ "$(parts_in_index "${content_data}")" = "${part}" ]
  run grep -rF -- "-checksum" "${tree}"
  [ "$status" -eq 1 ]

  grep -qF "Gave 1 Secret(s) and 1 content data part(s) their checksum names:" "${TEST_RUN_BASE}/work/container.log"
}

@test "checksum-secrets names a content data part for the Secret names in it: a changed value is a new Secret, and so a new part" {
  write_secret "${tree}/my-app/secret.yaml" "my-app-secret-checksum" "first-password"
  write_content_data "${content_data}" "my-app-secret-checksum"
  run checksum-secrets
  [ "$status" -eq 0 ]
  local first_part
  first_part=$(name_in "${content_data}/kaptain-environment-content-data-1.yaml")

  # The same build's files again, with the same value and then another
  rm -rf "${tree}" "${TEST_RUN_BASE}/work/audit"
  write_secret "${tree}/my-app/secret.yaml" "my-app-secret-checksum" "first-password"
  write_content_data "${content_data}" "my-app-secret-checksum"
  run checksum-secrets
  [ "$status" -eq 0 ]
  [ "$(name_in "${content_data}/kaptain-environment-content-data-1.yaml")" = "${first_part}" ]

  # Only so if the part is named after the Secret: before, it would hold the
  # marker both times and get the one name
  rm -rf "${tree}" "${TEST_RUN_BASE}/work/audit"
  write_secret "${tree}/my-app/secret.yaml" "my-app-secret-checksum" "second-password"
  write_content_data "${content_data}" "my-app-secret-checksum"
  run checksum-secrets
  [ "$status" -eq 0 ]
  [ "$(name_in "${content_data}/kaptain-environment-content-data-1.yaml")" != "${first_part}" ]
}

@test "checksum-secrets names a content data part left for it even when no Secret is" {
  write_secret "${tree}/my-app/secret.yaml" "my-app-secret"
  write_content_data "${content_data}" "my-app-secret"

  run checksum-secrets
  [ "$status" -eq 0 ]
  [[ "$(name_in "${content_data}/kaptain-environment-content-data-1.yaml")" =~ ^kaptain-environment-content-data-1-[a-z2-7]{5}$ ]]
  [ "$(parts_in_index "${content_data}")" = "$(name_in "${content_data}/kaptain-environment-content-data-1.yaml")" ]
  grep -qF "Gave 0 Secret(s) and 1 content data part(s) their checksum names:" "${TEST_RUN_BASE}/work/container.log"
}

@test "checksum-secrets still fails on a ConfigMap's marker that is not a content data part's, and names nothing" {
  write_secret "${tree}/my-app/secret.yaml" "my-app-secret-checksum"
  write_content_data "${content_data}" "my-app-secret-checksum"
  cat > "${tree}/my-app/configmap.yaml" << 'YAML'
apiVersion: v1
kind: ConfigMap
metadata:
  name: kaptain-environment-content-data-extra-configmap-checksum
YAML
  cp -R "${tree}" "${TEST_RUN_BASE}/before"

  run checksum-secrets
  [ "$status" -eq 69 ]
  grep -qxF "  my-app/configmap.yaml: ConfigMap kaptain-environment-content-data-extra-configmap-checksum" "${TEST_RUN_BASE}/work/notifications.log"
  run grep -F "kaptain-environment-content-data-1.yaml" "${TEST_RUN_BASE}/work/notifications.log"
  [ "$status" -eq 1 ]
  diff -r "${TEST_RUN_BASE}/before" "${tree}"
}

@test "checksum-secrets fails on a content data part that is not in the content data dir, and names nothing" {
  write_secret "${tree}/my-app/secret.yaml" "my-app-secret-checksum"
  # Loose at the top of the set, and a dir down inside the right one
  write_content_data "${tree}" "my-app-secret-checksum"
  write_content_data "${content_data}/deeper" "my-app-secret-checksum"
  cp -R "${tree}" "${TEST_RUN_BASE}/before"

  run checksum-secrets
  [ "$status" -eq 69 ]
  grep -qxF "  kaptain-environment-content-data-1.yaml: ConfigMap kaptain-environment-content-data-1-configmap-checksum" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qxF "  kaptain-environment-content-data/deeper/kaptain-environment-content-data-1.yaml: ConfigMap kaptain-environment-content-data-1-configmap-checksum" "${TEST_RUN_BASE}/work/notifications.log"
  diff -r "${TEST_RUN_BASE}/before" "${tree}"
}

@test "checksum-secrets fails when two Secrets in the tree carry the same marked name" {
  write_secret "${tree}/run-child-one/secret.yaml" "my-app-secret-checksum" "first-password"
  write_secret "${tree}/run-child-two/secret.yaml" "my-app-secret-checksum" "second-password"

  run checksum-secrets
  [ "$status" -eq 69 ]
  grep -qxF "ERROR: Could not give the Secrets their checksum names - inspect ${audit_log}" "${TEST_RUN_BASE}/work/notifications.log"
  grep -qF "expected exactly 1" "${audit_log}"
}

@test "checksum-secrets fails as an internal error when a Secret template is still there: it runs after assemble-secrets" {
  write_secret "${tree}/secret.template.yaml" "my-app-secret-checksum"
  cp -R "${tree}" "${TEST_RUN_BASE}/before"

  run checksum-secrets
  [ "$status" -eq 42 ]
  grep -qxF "ERROR: Secret templates are still in ${tree} - checksum-secrets has to run after assemble-secrets" "${TEST_RUN_BASE}/work/notifications.log"
  diff -r "${TEST_RUN_BASE}/before" "${tree}"
}

@test "checksum-secrets fails as an internal error when there is no manifests work dir" {
  rmdir "${tree}"

  run checksum-secrets
  [ "$status" -eq 42 ]
  [[ "$output" == *"Manifests work directory does not exist: ${tree}"* ]]
}
