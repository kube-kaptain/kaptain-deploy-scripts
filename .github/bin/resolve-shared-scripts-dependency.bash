#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# resolve-shared-scripts-dependency.bash
#
# Extracts shared scripts from the pinned kaptain-shared-scripts image and writes
# them into src/scripts/. Fails if the result differs from what is already committed,
# ensuring vendored files always match the pinned version.
#
# Run locally to update vendored files after bumping KaptainSharedScriptsVersion.
# Run in CI (pre-tagging tests) as an integrity check.
#
# Requires: BUILD_SCRIPTS_REPO_ROOT, IMAGE_BUILD_COMMAND, git, jq
#
set -euo pipefail

VERSION_FILE="src/config/KaptainSharedScriptsVersion"

EXTRACT_SCRIPT="${BUILD_SCRIPTS_REPO_ROOT:?BUILD_SCRIPTS_REPO_ROOT is required: a build sets it, and by hand it is the path to a clone of the build scripts}/src/scripts/util/extract-oci-image"

if [[ ! -x "${EXTRACT_SCRIPT}" ]]; then
  echo "ERROR: extract-oci-image not found or not executable: ${EXTRACT_SCRIPT}" >&2
  exit 1
fi

export IMAGE_BUILD_COMMAND="${IMAGE_BUILD_COMMAND:?IMAGE_BUILD_COMMAND is required: a build sets it, and by hand it is podman or docker}"

# Supply defaults for direct local runs
BUILD_PLATFORM="${BUILD_PLATFORM:-local}"
export BUILD_PLATFORM
OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH:-kaptain-out}"
export OUTPUT_SUB_PATH
EXTRACT_DIR="${OUTPUT_SUB_PATH}/shared-scripts/all"

if [[ ! -f "${VERSION_FILE}" ]]; then
  echo "ERROR: Shared scripts version file not found: ${VERSION_FILE}" >&2
  exit 1
fi

VERSION="$(cat "${VERSION_FILE}")"
if [[ -z "${VERSION}" ]]; then
  echo "ERROR: Shared scripts version file is empty: ${VERSION_FILE}" >&2
  exit 1
fi

IMAGE="ghcr.io/kube-kaptain/kaptain/kaptain-shared-scripts:${VERSION}"

rm -rf "${EXTRACT_DIR}"
mkdir -p "${EXTRACT_DIR}"

echo "Resolving shared scripts dependency: ${IMAGE}"

"${EXTRACT_SCRIPT}" "${IMAGE}" "${EXTRACT_DIR}"

EXTRACTED="${EXTRACT_DIR}/scripts"

# Everything in the image is taken. A script is in shared because both the
# build and the deploy scripts use it, so there is nothing to choose between.
#
# Which files here came from it is kept in a committed list, one path per line
# under src/scripts. lib/, plugins/ and util/ hold files of our own beside the
# shared ones, so a dir cannot simply be replaced: the list is what lets a file
# that a later version drops be removed here too.
FILES_FILE="src/state/KaptainSharedScriptsFiles"

# A path from either list is only ever used under src/scripts
refuse_unsafe_path() {
  case "$1" in
    /* | ../* | */../* | */..)
      echo "ERROR: refusing a shared file path that leaves src/scripts: $1" >&2
      exit 1
      ;;
  esac
}

# Every path the import can touch. Only these are compared with what is
# committed: this repo is rarely free of other work in progress, and that is
# none of this script's business.
imported_paths=("${FILES_FILE}")

# Out with what the last version brought
removed=0
if [[ -f "${FILES_FILE}" ]]; then
  while IFS= read -r shared_file; do
    [[ -n "${shared_file}" ]] || continue
    refuse_unsafe_path "${shared_file}"
    if [[ -f "src/scripts/${shared_file}" && ! -f "${EXTRACTED}/${shared_file}" ]]; then
      echo "  No longer in the image, removing: ${shared_file}"
      removed=$((removed + 1))
    fi
    rm -f "src/scripts/${shared_file}"
    imported_paths+=("src/scripts/${shared_file}")
  done < "${FILES_FILE}"
fi

# In with everything this one has, modes as they are in the image
mkdir -p "$(dirname "${FILES_FILE}")"
(cd "${EXTRACTED}" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) > "${FILES_FILE}"
taken=0
while IFS= read -r shared_file; do
  refuse_unsafe_path "${shared_file}"
  mkdir -p "$(dirname "src/scripts/${shared_file}")"
  cp -p "${EXTRACTED}/${shared_file}" "src/scripts/${shared_file}"
  imported_paths+=("src/scripts/${shared_file}")
  taken=$((taken + 1))
done < "${FILES_FILE}"

if [[ ${taken} -eq 0 ]]; then
  echo "ERROR: ${IMAGE} holds no scripts at all" >&2
  exit 1
fi

echo "Shared scripts written: ${taken} taken, ${removed} removed. Verifying against committed files..."

# What the files are held against. On a build server that is the commit being
# built, and nothing counts that is not in it. By hand it is the index, so an
# update can be staged and checked before it is committed.
on_build_server=false
if [[ "${BUILD_MODE:-local}" == "build_server" ]]; then
  on_build_server=true
fi

imported_diff() {
  if [[ "${on_build_server}" == "true" ]]; then
    git diff "$@" HEAD -- "${imported_paths[@]}"
  else
    git diff "$@" -- "${imported_paths[@]}"
  fi
}

known_to_git() {
  if [[ "${on_build_server}" == "true" ]]; then
    git cat-file -e "HEAD:$1" 2> /dev/null
  else
    git ls-files --error-unmatch -- "$1" > /dev/null 2>&1
  fi
}

if ! imported_diff --quiet; then
  echo "ERROR: The following files differ after dependency resolution:"
  echo ""
  imported_diff --name-only
  echo ""
  echo "ERROR: In repo shared scripts do not match those from ${IMAGE}"
  echo "  Run .github/bin/resolve-shared-scripts-dependency.bash locally and review/commit the changes."
  exit 1
fi

# git diff says nothing of a file git has never been told about, and a build
# would ship one new in the image without it ever being committed here
unknown=""
while IFS= read -r shared_file; do
  if ! known_to_git "src/scripts/${shared_file}"; then
    unknown="${unknown}src/scripts/${shared_file}
"
  fi
done < "${FILES_FILE}"
if ! known_to_git "${FILES_FILE}"; then
  unknown="${unknown}${FILES_FILE}
"
fi
if [[ -n "${unknown}" ]]; then
  echo "ERROR: The following files are new after dependency resolution and not added:"
  echo ""
  printf '%s' "${unknown}"
  echo ""
  echo "ERROR: In repo shared scripts do not match those from ${IMAGE}"
  echo "  Run .github/bin/resolve-shared-scripts-dependency.bash locally and review/commit the changes."
  exit 1
fi

echo "Shared scripts verified: identical to ${IMAGE}"
