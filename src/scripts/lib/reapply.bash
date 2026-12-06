#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Shared by the scripts that compare a set of manifests with the cluster and
# reapply it when it differs: a run-platform's own set and its seeded children.

# The image of every container and init container, wherever the pod spec sits
# (a Deployment's template, a CronJob's job template and so on). Matched by
# position in a containers list, so an "image" key anywhere else, a ConfigMap's
# data or an image volume say, is left alone.
# shellcheck disable=SC2016,SC2034 # A yq expression, not shell; used by sourcing scripts
CONTAINER_IMAGES='.. | select(tag == "!!map" and has("image")) | select(path | join("/") | test("/(containers|initContainers)/[0-9]+$")) | .image'

# What a compare ignores, stripped from both the live object and the object an
# apply would make before the two are compared:
#
#   - status and the server's own bookkeeping
#   - Kaptain's own labels and annotations, which change with every build:
#     every kaptain.org/ key, and app.kubernetes.io/version, which the
#     generators also stamp. On the object, its pod template and its job
#     template. Every other label and annotation counts, whoever put it there.
#   - the tag or digest of each container image. The repository still counts.
#     The image auto-updater owns the tag, so a newer one is not a difference.
# shellcheck disable=SC2016,SC2034 # A yq expression, not shell; used by sourcing scripts
COMPARE_STRIP='
  del(.status)
  | del(
      .metadata.managedFields,
      .metadata.resourceVersion,
      .metadata.generation,
      .metadata.uid,
      .metadata.creationTimestamp,
      .metadata.selfLink
    )
  | del(
      (.metadata, .spec.template.metadata, .spec.jobTemplate.metadata, .spec.jobTemplate.spec.template.metadata)
      | (.labels, .annotations)
      | .[]
      | select((key | test("^kaptain\.org/")) or key == "app.kubernetes.io/version")
    )
  | ('"${CONTAINER_IMAGES}"') |= (sub("@.*$"; "") | sub(":[^:/]*$"; ""))
'

# Whether a manifest file is the CronJob that runs an environment's deploys in
# job mode: named plainly for the environment, suspended, and carrying keelson
# annotations, since keelson is what mutates and triggers it. Any other CronJob
# in the same set is just one of that environment's ordinary resources.
# shellcheck disable=SC2016 # A yq expression, not shell
is_deployer_cronjob() {
  local file="$1"
  local deployer="$2"
  [[ "$(DEPLOYER="${deployer}" yq '.kind == "CronJob" and .metadata.name == strenv(DEPLOYER) and .spec.suspend == true and ((.metadata.annotations // {}) | keys | any_c(test("^keelson\.pro/")))' "${file}")" == "true" ]]
}

# Whether a manifest file is the Deployment that runs an environment's deploys
# in deployment mode: the one named plainly for the environment.
# shellcheck disable=SC2016 # A yq expression, not shell
is_deployer_deployment() {
  local file="$1"
  local deployer="$2"
  [[ "$(DEPLOYER="${deployer}" yq '.kind == "Deployment" and .metadata.name == strenv(DEPLOYER)' "${file}")" == "true" ]]
}

# The field manager every deploy of this environment applies under
field_manager() {
  printf 'kaptain/%s/%s' "${ENVIRONMENT_TYPE:-}" "${ENVIRONMENT:-}"
}

# The differences a compare found, on one line for a chat message:
# "deployment.yaml differs, configmap.yaml missing"
differences_summary() {
  local differences_file="$1"
  local summary=""
  local difference
  while IFS= read -r difference; do
    summary+="${summary:+, }${difference}"
  done < "${differences_file}"
  printf '%s' "${summary}"
}

# An image reference without its tag, empty if it has no tag to compare:
# untagged, or pinned by digest. The tag is what follows the last colon, but
# only when that colon is in the last path segment, so a registry port is not
# mistaken for one.
image_repository() {
  local image="$1"
  if [[ "${image}" != *@* && "${image##*/}" == *:* ]]; then
    printf '%s' "${image%:*}"
  fi
}

# The newer tag a live object runs of an image a manifest file declares, where
# it runs one: "<tag in the file> <newer live tag>" for the first such image.
# Nothing when the live object is on no newer tag than the file. Newer is
# version order, and an image only counts as the same one when its registry,
# namespace and name all match.
#
#   newer_live_tag <file> <live object as JSON>
newer_live_tag() {
  local file="$1"
  local live="$2"
  local image repository tag live_image live_tag newer
  while IFS= read -r image; do
    repository=$(image_repository "${image}")
    [[ -n "${repository}" ]] || continue
    tag="${image##*:}"

    while IFS= read -r live_image; do
      [[ "$(image_repository "${live_image}")" == "${repository}" ]] || continue
      live_tag="${live_image##*:}"
      [[ "${live_tag}" != "${tag}" ]] || continue

      newer=$(printf '%s\n%s\n' "${tag}" "${live_tag}" | sort -V | tail -n 1)
      if [[ "${newer}" == "${live_tag}" ]]; then
        printf '%s %s' "${tag}" "${live_tag}"
        return 0
      fi
    done < <(yq -p=json "${CONTAINER_IMAGES}" <<< "${live}")
  done < <(yq "${CONTAINER_IMAGES}" "${file}" | sort -u)
}

# Reapplying a deployer CronJob that keelson also writes to.
#
# Keelson moves a deployer CronJob's image tag when it finds a newer one, and
# starts a Job from it when it does. A reapply that read the CronJob, applied,
# and then looked again to see whether it had changed could take keelson's
# change, made in between, for its own, and start a second Job.
#
# So the CronJob is applied by itself, ahead of the rest of its set, with the
# resourceVersion it had when it was read written into it. The API server
# refuses that apply if anything has written to the CronJob since. Refused, the
# reapply looks at everything again and tries once more. Accepted, nothing came
# between the read and the write, so whatever differs between the two is the
# reapply's own doing, and is read from what the apply itself returns: there is
# no second look at the cluster to race against.
#
# It tries REAPPLY_TRIES times, pausing REAPPLY_RETRY_PAUSE seconds before the
# second and twice as long again before each one after: 5, 10, 20, 40.
REAPPLY_TRIES="${REAPPLY_TRIES:-5}"
REAPPLY_RETRY_PAUSE="${REAPPLY_RETRY_PAUSE:-5}"

# How long to pause after a try that was refused, by its number from 1
reapply_retry_pause() {
  printf '%s' "$(( REAPPLY_RETRY_PAUSE << ($1 - 1) ))"
}

# The live object a manifest file declares, as JSON on stdout. Nothing when it
# is not in the cluster. Fails, with what the cluster said on stderr, when it
# cannot be read.
live_object() {
  local file="$1"
  local error_file
  error_file="$(mktemp)"

  if k2 "${0##*/}" get -f "${file}" -o json 2> "${error_file}"; then
    rm -f "${error_file}"
  elif grep -q "(NotFound)" "${error_file}"; then
    rm -f "${error_file}"
  else
    cat "${error_file}" >&2
    rm -f "${error_file}"
    return 1
  fi
}

# The template of a workload from its object as JSON on stdin: a Deployment's
# pod template, a CronJob's job template. What the workload runs.
workload_template() {
  yq -p=json -o=yaml '.spec.jobTemplate // .spec.template // ""'
}

# Apply one manifest file on condition that its live object is still at the
# resourceVersion given.
#
#   apply_at_version <file> <resourceVersion> <result file> <errors file>
#
# The object as it is after the apply goes to the result file as JSON, and what
# the cluster said to the errors file. Sets APPLY_REFUSED_AS_STALE to true when
# it failed because something had written to the object since that version,
# false for any other outcome. The file itself is left as it was.
APPLY_REFUSED_AS_STALE=false
apply_at_version() {
  local file="$1"
  local at_version="$2"
  local result="$3"
  local errors="$4"
  local status=0

  # Each step answers for itself: this is called as the condition of an if,
  # where a failing step would not otherwise stop anything
  APPLY_REFUSED_AS_STALE=false
  AT_VERSION="${at_version}" yq --inplace '.metadata.resourceVersion = strenv(AT_VERSION)' "${file}" 2> "${errors}" || return
  apply2 "${0##*/}" "${file}" -o json > "${result}" 2> "${errors}" || status=$?
  yq --inplace 'del(.metadata.resourceVersion)' "${file}" 2>> "${errors}" || return

  if [[ ${status} -ne 0 ]] && grep -q "the object has been modified" "${errors}"; then
    APPLY_REFUSED_AS_STALE=true
  fi
  return "${status}"
}

# Apply a set, all but one file of it, which has been applied already. The file
# is moved aside for the apply and put back whatever comes of it. What the
# cluster said goes to the log given, replacing what was there.
#
#   apply_all_but <set dir> <file> <log>
apply_all_but() {
  local set_dir="$1"
  local file="$2"
  local apply_log="$3"
  local aside
  aside="$(mktemp -d)"
  local status=0

  # Each step answers for itself, as in apply_at_version
  mv "${file}" "${aside}/" || return
  apply2 "${0##*/}" "${set_dir}" > "${apply_log}" 2>&1 || status=$?
  mv "${aside}/$(basename "${file}")" "${file}" || return
  rmdir "${aside}" || return
  return "${status}"
}

# The live template of the workload a manifest file declares: a Deployment's pod
# template, a CronJob's job template. Empty when the workload is not in the
# cluster. Read before and after an apply, it says whether the apply changed
# what the workload runs.
live_workload_template() {
  local file="$1"
  local document
  local error_file
  error_file="$(mktemp)"

  if document=$(k2 "${0##*/}" get -f "${file}" -o yaml 2> "${error_file}"); then
    rm -f "${error_file}"
    yq '.spec.jobTemplate // .spec.template // ""' <<< "${document}"
  elif grep -q "(NotFound)" "${error_file}"; then
    rm -f "${error_file}"
  else
    cat "${error_file}" >&2
    rm -f "${error_file}"
    return 1
  fi
}
