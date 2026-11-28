#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Shared by the clean up scripts and by the validation of the files they read.

# Where the files naming the kinds clean up never looks at are: every *.txt in
# this dir. It ships beside the scripts. CLEAN_UP_EXCLUDED_KINDS_DIR puts it
# somewhere else.
clean_up_excluded_kinds_dir() {
  local lib_dir
  lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  printf '%s' "${CLEAN_UP_EXCLUDED_KINDS_DIR:-${lib_dir}/../data/clean-up-excluded-kinds}"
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
