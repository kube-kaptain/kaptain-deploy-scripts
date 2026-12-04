#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Shared by the scripts that check a dir of manifests before kubectl is given
# it whole: the complete tree, and what each child has delegated.
#
# kubectl -R -f <dir> reads every .yaml, .yml and .json under the dir, and only
# in lowercase. It reads a dot file, and what is in a dot dir, like any other.
# So what a dir may hold has to be settled by something that looks at all of
# it the way kubectl will, and one rule decides it:
#
#   - A file or a dir whose name begins with a dot may not be there, whatever
#     it is. One could be applied without anyone meaning it to be.
#   - Any other file has to end in .yaml. A .yml or a .json would be applied
#     without ever being checked, and a .YAML silently not applied at all.

# Said under the count of dot files and dot dirs found, ahead of the list
# shellcheck disable=SC2034 # Used by the scripts that source this
MANIFEST_SET_DOT_WHY="kubectl reads a dot file or a dot dir like any other, so one could be applied without anyone meaning it to be. Remove them from the set:"

# Walk a dir and sort what is in it by that rule.
#
#   walk_manifest_set <dir> <dir that what is reported is named from>
#
# Sets:
#
#   MANIFEST_SET_FILES      every .yaml file that may be there, as its full
#                           path, in the order of the tree
#   MANIFEST_SET_DOT        each dot file, and each dot dir with how many files
#                           are inside it, as it is to be reported:
#                             app/.configmap-old.yaml
#                             app/.hidden/ (with 7 files inside)
#                           A dot dir is there once, however much is in it.
#   MANIFEST_SET_NOT_YAML   each other file that does not end in .yaml, as it
#                           is to be reported
#
# Starts no process: the walk is the shell's own. It turns globstar and
# nullglob on and leaves them on, for the caller to turn off when it is done
# with them.
MANIFEST_SET_FILES=()
MANIFEST_SET_DOT=()
MANIFEST_SET_NOT_YAML=()
walk_manifest_set() {
  local dir="$1"
  local named_from="$2"
  MANIFEST_SET_FILES=()
  MANIFEST_SET_DOT=()
  MANIFEST_SET_NOT_YAML=()

  # The dot entries in the order they are met, whether each is a dir, and how
  # many files are inside each dir
  local dot_entries=()
  local -A dot_is_dir=()
  local -A files_inside=()

  local entry within before rest dot_entry
  shopt -s globstar nullglob dotglob
  for entry in "${dir}"/**/*; do
    # The path under the dir, with a slash in front so that a dot at the very
    # top is found the same way as one further down
    within="/${entry#"${dir}/"}"

    if [[ "${within}" == */.* ]]; then
      # The first part of the path that begins with a dot is what is reported:
      # the dot file itself, or the dot dir this is somewhere inside
      before="${within%%/.*}"
      rest="${within#"${before}/"}"
      dot_entry="${before}/${rest%%/*}"

      if [[ "${within}" == "${dot_entry}" ]]; then
        dot_entries+=("${dot_entry}")
        if [[ -d "${entry}" ]]; then
          dot_is_dir["${dot_entry}"]=true
          files_inside["${dot_entry}"]=0
        fi
      elif [[ -f "${entry}" ]]; then
        files_inside["${dot_entry}"]=$(( ${files_inside["${dot_entry}"]:-0} + 1 ))
      fi
      continue
    fi

    [[ -f "${entry}" ]] || continue
    if [[ "${entry}" != *.yaml ]]; then
      MANIFEST_SET_NOT_YAML+=("${entry#"${named_from}/"}")
      continue
    fi
    MANIFEST_SET_FILES+=("${entry}")
  done
  shopt -u dotglob

  local reported inside
  for dot_entry in "${dot_entries[@]}"; do
    reported="${dir}${dot_entry}"
    reported="${reported#"${named_from}/"}"
    if [[ "${dot_is_dir["${dot_entry}"]:-}" == "true" ]]; then
      inside="${files_inside["${dot_entry}"]}"
      if [[ "${inside}" -eq 1 ]]; then
        reported+="/ (with 1 file inside)"
      else
        reported+="/ (with ${inside} files inside)"
      fi
    fi
    MANIFEST_SET_DOT+=("${reported}")
  done
}
