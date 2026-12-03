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
# Requires: podman or docker (or IMAGE_BUILD_COMMAND if set), git, OUTPUT_SUB_PATH
#
set -euo pipefail

BUILD_SCRIPTS_TAG="1.0.86"

if [[ -n "${KAPTAIN_BUILD_SCRIPTS_REPO_ROOT:-}" ]]; then
  BUILD_SCRIPTS_WORKTREE="${KAPTAIN_BUILD_SCRIPTS_REPO_ROOT}/kaptain-out/build-scripts"
  git -C "${KAPTAIN_BUILD_SCRIPTS_REPO_ROOT}" fetch origin
  git -C "${KAPTAIN_BUILD_SCRIPTS_REPO_ROOT}" worktree add kaptain-out/build-scripts "${BUILD_SCRIPTS_TAG}"
  trap 'git -C "${KAPTAIN_BUILD_SCRIPTS_REPO_ROOT}" worktree remove --force kaptain-out/build-scripts 2>/dev/null || true' EXIT
  EXTRACT_SCRIPT="${BUILD_SCRIPTS_WORKTREE}/src/scripts/util/extract-oci-image"
else
  EXTRACT_SCRIPT="${BUILD_SCRIPTS_REPO_ROOT:?BUILD_SCRIPTS_REPO_ROOT is required (set by build wrapper or KAPTAIN_BUILD_SCRIPTS_REPO_ROOT for local pinning)}/src/scripts/util/extract-oci-image"
fi

VERSION_FILE="src/config/KaptainSharedScriptsVersion"

if [[ -z "${IMAGE_BUILD_COMMAND:-}" ]]; then
  if command -v podman >/dev/null 2>&1; then
    IMAGE_BUILD_COMMAND="podman"
  elif command -v docker >/dev/null 2>&1; then
    IMAGE_BUILD_COMMAND="docker"
  else
    echo "ERROR: neither 'podman' nor 'docker' found on PATH (or set IMAGE_BUILD_COMMAND)" >&2
    exit 1
  fi
fi
export IMAGE_BUILD_COMMAND

OUTPUT_SUB_PATH="${OUTPUT_SUB_PATH:-target}"
EXTRACT_DIR="${OUTPUT_SUB_PATH}/shared-scripts/all"

VERSION="$(cat "${VERSION_FILE}")"
IMAGE="ghcr.io/kube-kaptain/kaptain/kaptain-shared-scripts:${VERSION}"

rm -rf "${EXTRACT_DIR}"
mkdir -p "${EXTRACT_DIR}"

echo "Resolving shared scripts dependency: ${IMAGE}"

"${EXTRACT_SCRIPT}" "${IMAGE}" "${EXTRACT_DIR}"

EXTRACTED="${EXTRACT_DIR}/scripts"

# Everything in the image is taken. A script is in shared because both the
# build and these deploy scripts use it, so there is nothing to choose between.
#
# Which files here came from it is kept in a committed list, one path per line
# under src/scripts. lib/ and util/ hold files of our own beside the shared
# ones, so a dir cannot simply be replaced: the list is what lets a file that a
# later version drops be removed here too.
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
  taken=$((taken + 1))
done < "${FILES_FILE}"

if [[ ${taken} -eq 0 ]]; then
  echo "ERROR: ${IMAGE} holds no scripts at all" >&2
  exit 1
fi

echo "Shared scripts written: ${taken} taken, ${removed} removed. Verifying against committed files..."

if ! git diff --quiet; then
  echo "ERROR: The following files differ after dependency resolution:"
  echo ""
  git diff --name-only
  echo ""
  echo "ERROR: In repo shared scripts do not match those from ${IMAGE}"
  echo "  Run .github/bin/resolve-shared-scripts-dependency.bash locally and review/commit the changes."
  exit 1
fi

# git diff says nothing of a file git has never been told about, and a build
# would package one new in the image without it ever being committed here
unknown=""
while IFS= read -r shared_file; do
  if ! git ls-files --error-unmatch -- "src/scripts/${shared_file}" > /dev/null 2>&1; then
    unknown="${unknown}src/scripts/${shared_file}
"
  fi
done < "${FILES_FILE}"
if ! git ls-files --error-unmatch -- "${FILES_FILE}" > /dev/null 2>&1; then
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
