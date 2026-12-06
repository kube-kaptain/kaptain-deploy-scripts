#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Shared by the clean up scripts and by the validation of the files they read.

# Where the files naming the kinds clean up never looks at are: every *.txt in
# this dir. It ships beside the scripts. CLEAN_UP_EXCLUDED_KINDS_DIR puts it
# somewhere else.
clean_up_excluded_kinds_dir() {
  printf '%s' "${CLEAN_UP_EXCLUDED_KINDS_DIR:-${RUN_BASE_PATH:-/kd}/bin/data/clean-up-excluded-kinds}"
}

# Whether a kind is one clean up decides about itself, so that no file may:
# ConfigMap, Secret and Job have retention rules of their own, Namespace is
# overseen separately, and removing a CustomResourceDefinition removes every
# resource of its kind.
# Its name and API group.
decided_by_clean_up() {
  case "$1|$2" in
    "ConfigMap|" | "Secret|" | "Job|batch" | "Namespace|" | "CustomResourceDefinition|apiextensions.k8s.io")
      return 0
      ;;
  esac
  return 1
}

# Whether an owner of one kind can own a thing of another, so that its owner
# reference counts at all. An owner reference can be written onto anything by
# anyone, so one is not taken on trust.
#
#   owner_counts <owner's kind> <owner's API group> <owned kind> <owned API group>
#
# A kind of Kubernetes' own owns only what the controller for it makes, which
# is the list below. Any other reference from one counts for nothing: a
# ConfigMap owns nothing, and a Deployment owns its ReplicaSets and not a Pod.
#
# A custom resource can own anything: what an operator makes for one is not
# ours to know. Which kinds are Kubernetes' own goes by a list of its API
# groups and not by how a group's name ends, since gateway.networking.k8s.io
# and others like it hold custom resources.
owner_counts() {
  case "$2" in
    "" | apps | batch | autoscaling | policy | networking.k8s.io | rbac.authorization.k8s.io | storage.k8s.io | coordination.k8s.io | discovery.k8s.io | events.k8s.io | scheduling.k8s.io | node.k8s.io | certificates.k8s.io | admissionregistration.k8s.io | apiextensions.k8s.io | apiregistration.k8s.io | flowcontrol.apiserver.k8s.io | resource.k8s.io) ;;
    *)
      return 0
      ;;
  esac
  case "$1|$2 owns $3|$4" in
    "Deployment|apps owns ReplicaSet|apps" | \
      "ReplicaSet|apps owns Pod|" | \
      "ReplicationController| owns Pod|" | \
      "StatefulSet|apps owns Pod|" | \
      "StatefulSet|apps owns ControllerRevision|apps" | \
      "StatefulSet|apps owns PersistentVolumeClaim|" | \
      "DaemonSet|apps owns Pod|" | \
      "DaemonSet|apps owns ControllerRevision|apps" | \
      "CronJob|batch owns Job|batch" | \
      "Job|batch owns Pod|" | \
      "Pod| owns PersistentVolumeClaim|")
      return 0
      ;;
  esac
  return 1
}

# Where the files naming the resources clean up never removes are: every *.txt
# in this dir. It ships beside the scripts. CLEAN_UP_EXCLUDED_RESOURCES_DIR
# puts it somewhere else.
clean_up_excluded_resources_dir() {
  printf '%s' "${CLEAN_UP_EXCLUDED_RESOURCES_DIR:-${RUN_BASE_PATH:-/kd}/bin/data/clean-up-excluded-resources}"
}

# Read those files into CLEAN_UP_EXCLUDED_RESOURCES, one entry to a line as
# <kind>|<api group>|<how>|<value>|<reason>|<file>. validate-clean-up-exclusions
# has checked them before the deploy began.
CLEAN_UP_EXCLUDED_RESOURCES=()
load_excluded_resources() {
  local file line
  CLEAN_UP_EXCLUDED_RESOURCES=()
  shopt -s nullglob
  for file in "$(clean_up_excluded_resources_dir)"/*.txt; do
    while IFS= read -r line || [[ -n "${line}" ]]; do
      [[ -n "${line}" && "${line}" != "#"* ]] || continue
      CLEAN_UP_EXCLUDED_RESOURCES+=("${line}|${file##*/}")
    done < "${file}"
  done
  shopt -u nullglob
}

# The first of those entries that names a resource, as <reason>|<file>, or
# nothing and a failure if none does. Given the resource's kind, API group,
# name, type (a Secret's), labels as key=value,key=value and annotation keys as
# key,key.
excluded_resource() {
  local kind="$1"
  local group="$2"
  local name="$3"
  local secret_type="$4"
  local labels=",$5,"
  local annotations=",$6,"
  local entry entry_kind entry_group how value reason file
  for entry in ${CLEAN_UP_EXCLUDED_RESOURCES[@]+"${CLEAN_UP_EXCLUDED_RESOURCES[@]}"}; do
    IFS='|' read -r entry_kind entry_group how value reason file <<< "${entry}"
    [[ "${entry_kind}" == "${kind}" && "${entry_group}" == "${group}" ]] || continue
    case "${how}" in
      name)
        # shellcheck disable=SC2053 # Unquoted on purpose: the value may be a glob
        [[ "${name}" == ${value} ]] || continue
        ;;
      type)
        [[ "${secret_type}" == "${value}" ]] || continue
        ;;
      label)
        if [[ "${value}" == *=* ]]; then
          [[ "${labels}" == *",${value},"* ]] || continue
        else
          [[ "${labels}" == *",${value}="* ]] || continue
        fi
        ;;
      annotation)
        [[ "${annotations}" == *",${value},"* ]] || continue
        ;;
      *)
        continue
        ;;
    esac
    printf '%s|%s' "${reason}" "${file}"
    return 0
  done
  return 1
}
