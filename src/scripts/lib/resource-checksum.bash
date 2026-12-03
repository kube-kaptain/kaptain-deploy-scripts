#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# resource-checksum.bash - Checksum-marked resource renaming with tree-wide
# reference rewrite. See todo-checked/ResourceChecksum.md for the design.
#
# The '-<kind>-checksum' name marker is replaced by the hash
# (app-configmap-checksum -> app-x2y5z). A name ending '-checksum' without its
# own lowercased kind fragment may be a legitimate name, so it only warns.
#
# Kinds are taken in order-file sequence, each hashed over its current document
# so earlier rewrites count, then its references are rewritten before the next.
#
# A Secret in a *.template.yaml is left alone: its document is not final until
# its tokens have values. A build that holds the encrypted values renames those
# itself first (main/kubernetes-run-finalise), with the functions here. A deploy
# runs this once they are finished documents.
#
# The rename is one bounded text rewrite across the tree, the resource's own
# metadata.name included: marked names are unique and may appear anywhere
# (env values, CRD fields, annotations, comments). Name characters are the
# Kubernetes set [a-z0-9.-] and anything else is a boundary, so
# wtf-bbq-configmap-checksum cannot match inside omg-wtf-bbq-configmap-checksum
# or omg.wtf-bbq-configmap-checksum. Each rewrite is verified: the old name is
# gone, exactly one resource of the kind carries the new name, and every other
# marked name occurs as often as before. Any failure fails the caller.
#
# Usage: checksum_tree <tree> <order-file>
#
# Configuration env vars (read here, set by the caller):
#   RESOURCE_CHECKSUM_LENGTH    Suffix length in Base32 chars. Default 5.
#                               Warns <4 or >12. Hard-fails >52
#                               (SHA-256 has 256 bits = 52 Base32 chars).
#
# Requires log, log_error and log_warning from the caller's lib/log.bash.
#
# Required tools: yq 4, find, sed, sha256sum (via hash-base32.sh).

# shellcheck source=src/scripts/lib/hash-base32.sh
RESOURCE_CHECKSUM_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${RESOURCE_CHECKSUM_LIB_DIR}/hash-base32.sh"

# Sets RESOURCE_CHECKSUM_LENGTH in place instead of printing it, so warnings
# are not swallowed by a command substitution.
resource_checksum_length() {
  local length="${RESOURCE_CHECKSUM_LENGTH:-5}"
  if [[ ! "${length}" =~ ^[0-9]+$ ]]; then
    log_error "RESOURCE_CHECKSUM_LENGTH must be a positive integer, got '${length}'"
    return 1
  fi
  if (( length > 52 )); then
    log_error "RESOURCE_CHECKSUM_LENGTH=${length} exceeds 52 (SHA-256 only yields 52 Base32 chars)"
    return 1
  fi
  if (( length < 4 )); then
    log_warning "RESOURCE_CHECKSUM_LENGTH=${length} (< 4); collision risk rises sharply"
  elif (( length > 12 )); then
    log_warning "RESOURCE_CHECKSUM_LENGTH=${length} (> 12); long suffixes hurt readability"
  fi
  RESOURCE_CHECKSUM_LENGTH="${length}"
}

# LC_ALL=C for a deterministic order. Same-kind reference chains only cascade
# when the referenced resource sorts first: the order file orders kinds, not
# resources within a kind. A real chain needs a dependency sort in the kind pass.
resource_checksum_find_yaml() {
  local tree="$1"
  find "${tree}" -type f -name '*.yaml' -print0 | LC_ALL=C sort -z
}

# Printed by the calling step.
RESOURCE_CHECKSUM_TOTAL_RESOURCES=0
RESOURCE_CHECKSUM_TOTAL_REFS=0
RESOURCE_CHECKSUM_TOTAL_REF_FILES=0

# Kubernetes object name rule (DNS subdomain). Kinds needing the stricter
# DNS label form are left to the API server.
is_kubernetes_name() {
  local name="$1"
  [[ ${#name} -le 253 ]] || return 1
  [[ "${name}" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?(\.[a-z0-9]([-a-z0-9]*[a-z0-9])?)*$ ]]
}

# Occurrence count of each name in <names> (one per line) across all YAML
# under <tree>, as '<count> <name>' lines. awk 1 ends every file with a
# newline so names cannot join across file boundaries.
marked_name_counts() {
  local tree="$1"
  local names="$2"
  find "${tree}" -type f -name '*.yaml' -exec awk 1 {} + \
    | tr -cs 'a-z0-9.-' '\n' | grep -xFf <(printf '%s\n' "${names}") | LC_ALL=C sort | uniq -c || true
}

# Rewrite bounded occurrences of <old> to <new> in all YAML under <tree>,
# renaming the resource itself along with every reference to it.
# Counting splits on non-name characters because a boundary-consuming regex
# undercounts adjacent matches.
rewrite_name_refs() {
  local tree="$1"
  local old="$2"
  local new="$3"

  if ! is_kubernetes_name "${old}"; then
    log_error "'${old}' is not a valid Kubernetes name; cannot rewrite it"
    return 1
  fi
  # '.' is the only regex metacharacter a valid name can hold.
  local old_re
  old_re=$(printf '%s' "${old}" | sed 's/\./\\./g')

  local file count
  local match_lines=""
  local match_count=0
  while IFS= read -r -d '' file; do
    count=$(tr -cs 'a-z0-9.-' '\n' < "${file}" | grep -cxF "${old}" || true)
    if [[ "${count}" -gt 0 ]]; then
      match_lines="${match_lines}${count}	${file}
"
      match_count=$((match_count + 1))
    fi
  done < <(resource_checksum_find_yaml "${tree}")

  log "  Found ${match_count} referring resources:"

  [[ "${match_count}" -eq 0 ]] && return 0

  # Loop to stability: occurrences sharing a boundary character ('x,x') need
  # re-runs. <new> cannot re-match <old>, so this terminates.
  local tmp line
  # \001 as the sed delimiter: nothing interpolated below can contain it.
  local sep=$'\001'
  while IFS= read -r line; do
    [[ -z "${line}" ]] && continue
    count="${line%%	*}"
    file="${line#*	}"
    tmp=$(mktemp)
    cp "${file}" "${tmp}"
    while :; do
      sed -E "s${sep}(^|[^a-z0-9.-])(${old_re})([^a-z0-9.-]|\$)${sep}\\1${new}\\3${sep}g" "${tmp}" > "${tmp}.next"
      if cmp -s "${tmp}" "${tmp}.next"; then
        rm -f "${tmp}.next"
        break
      fi
      mv "${tmp}.next" "${tmp}"
    done
    mv "${tmp}" "${file}"
    # shellcheck disable=SC2059 # fixed format
    log "$(printf '  %-2d references replaced in %s' "${count}" "${file#"${tree}"/}")"
    RESOURCE_CHECKSUM_TOTAL_REFS=$((RESOURCE_CHECKSUM_TOTAL_REFS + count))
    RESOURCE_CHECKSUM_TOTAL_REF_FILES=$((RESOURCE_CHECKSUM_TOTAL_REF_FILES + 1))
  done <<< "${match_lines}"
}

# Fail unless the rewrite of <old> to <new> left the tree consistent: <old>
# occurs nowhere, exactly one <kind> document is named <new>, and the other
# marked names in <names> still occur as in <counts-before>.
verify_rename() {
  local tree="$1"
  local kind="$2"
  local old="$3"
  local new="$4"
  local names="$5"
  local counts_before="$6"
  local failed=false

  local left
  left=$(find "${tree}" -type f -name '*.yaml' -exec awk 1 {} + \
    | tr -cs 'a-z0-9.-' '\n' | grep -cxF "${old}" || true)
  if [[ "${left}" -ne 0 ]]; then
    log_error "  '${old}' still occurs ${left} time(s) after renaming it to '${new}'"
    failed=true
  fi

  local named
  named=$(find "${tree}" -type f -name '*.yaml' -exec env KIND="${kind}" NAME="${new}" \
    yq ea 'select(.kind == env(KIND) and .metadata.name == env(NAME)) | .kind' {} + \
    | grep -cxF "${kind}" || true)
  if [[ "${named}" -ne 1 ]]; then
    log_error "  ${named} ${kind} resource(s) named '${new}' after the rename, expected exactly 1"
    failed=true
  fi

  local counts_after
  counts_after=$(marked_name_counts "${tree}" "${names}")
  if [[ "$(grep -v -E " ${old//./\\.}\$" <<< "${counts_before}" || true)" \
      != "$(grep -v -E " ${old//./\\.}\$" <<< "${counts_after}" || true)" ]]; then
    log_error "  Renaming '${old}' changed occurrences of other marked names:"
    log_error "  before: $(tr '\n' ' ' <<< "${counts_before}")"
    log_error "  after:  $(tr '\n' ' ' <<< "${counts_after}")"
    failed=true
  fi

  if ${failed}; then
    return 1
  fi
}

# Every checksum-marked resource in <tree>. Sets RESOURCE_CHECKSUM_INVENTORY to
# a 'file<TAB>kind<TAB>name' line for each, and RESOURCE_CHECKSUM_UNMARKED to
# the same for each whose name ends '-checksum' without its own kind's marker.
resource_checksum_inventory() {
  local tree="$1"
  RESOURCE_CHECKSUM_INVENTORY=""
  RESOURCE_CHECKSUM_UNMARKED=""
  local file doc_line doc_kind doc_name own_marker
  while IFS= read -r -d '' file; do
    while IFS= read -r doc_line; do
      doc_kind="${doc_line%%	*}"
      doc_name="${doc_line#*	}"
      [[ -z "${doc_name}" || "${doc_name}" == "null" ]] && continue
      [[ "${doc_name}" != *-checksum ]] && continue
      own_marker="-$(printf '%s' "${doc_kind}" | tr '[:upper:]' '[:lower:]')-checksum"
      if [[ "${doc_name}" != *"${own_marker}" ]]; then
        RESOURCE_CHECKSUM_UNMARKED="${RESOURCE_CHECKSUM_UNMARKED}${file}	${doc_kind}	${doc_name}
"
        continue
      fi
      RESOURCE_CHECKSUM_INVENTORY="${RESOURCE_CHECKSUM_INVENTORY}${file}	${doc_kind}	${doc_name}
"
    done < <(yq ea '(.kind // "") + "	" + (.metadata.name // "")' "${file}" 2>/dev/null || true)
  done < <(resource_checksum_find_yaml "${tree}")
}

# Whether a resource is a Secret in a *.template.yaml, which checksum_tree
# leaves alone.
resource_checksum_is_secret_template() {
  local file="$1"
  local kind="$2"
  [[ "${file}" == *.template.yaml && "${kind}" == "Secret" ]]
}

# Warn of one RESOURCE_CHECKSUM_UNMARKED entry.
resource_checksum_warn_unmarked() {
  local tree="$1"
  local entry="$2"
  local file="${entry%%	*}"
  local doc_kind own_marker
  doc_kind=$(printf '%s' "${entry}" | cut -f2)
  own_marker="-$(printf '%s' "${doc_kind}" | tr '[:upper:]' '[:lower:]')-checksum"
  log_warning "${file#"${tree}"/}: ${doc_kind} '${entry##*	}' ends '-checksum' but not '${own_marker}'; assuming legit resource name - not processed"
}

# Every marked name must be a valid Kubernetes name: the rewrite and its
# checks only work on name characters. All are reported before failing.
# Sets RESOURCE_CHECKSUM_NAMES to the names in <inventory>, one per line.
resource_checksum_check_names() {
  local tree="$1"
  local inventory="$2"
  RESOURCE_CHECKSUM_NAMES=""
  local invalid=0
  local entry file doc_name
  while IFS= read -r entry; do
    [[ -z "${entry}" ]] && continue
    file="${entry%%	*}"
    doc_name="${entry##*	}"
    if ! is_kubernetes_name "${doc_name}"; then
      log_error "  ${file#"${tree}"/}: '${doc_name}' is not a valid Kubernetes name"
      invalid=$((invalid + 1))
    fi
    RESOURCE_CHECKSUM_NAMES="${RESOURCE_CHECKSUM_NAMES}${doc_name}
"
  done <<< "${inventory}"
  if [[ "${invalid}" -gt 0 ]]; then
    log_error "${invalid} checksum-marked name(s) invalid; names are lowercase a-z, 0-9, '-' and '.'"
    return 1
  fi
}

# See the file header.
# Usage: checksum_tree <tree> <order-file>
checksum_tree() {
  local tree="$1"
  local order_file="$2"
  if [[ -z "${tree}" || -z "${order_file}" ]]; then
    log_error "checksum_tree: usage: <tree> <order-file>"
    return 1
  fi
  if [[ ! -d "${tree}" ]]; then
    log_error "checksum_tree: tree dir not found: ${tree}"
    return 1
  fi
  if [[ ! -f "${order_file}" ]]; then
    log_error "checksum_tree: order file not found: ${order_file}"
    return 1
  fi

  resource_checksum_length || return 1
  local length="${RESOURCE_CHECKSUM_LENGTH}"

  # --- 1. Inventory: file<TAB>kind<TAB>name, less the Secret templates ---
  resource_checksum_inventory "${tree}"
  local inventory=""
  local found=0
  local entry file doc_kind doc_name
  while IFS= read -r entry; do
    [[ -z "${entry}" ]] && continue
    file="${entry%%	*}"
    doc_kind=$(printf '%s' "${entry}" | cut -f2)
    resource_checksum_is_secret_template "${file}" "${doc_kind}" && continue
    inventory="${inventory}${entry}
"
    found=$((found + 1))
  done <<< "${RESOURCE_CHECKSUM_INVENTORY}"

  # Paths logged tree-relative; the step header states the base.
  log "Found ${found} resources with metadata.name -kind-checksum suffix marker:"
  while IFS= read -r entry; do
    [[ -z "${entry}" ]] && continue
    file="${entry%%	*}"
    log "  ${file#"${tree}"/}: ${entry##*	}"
  done <<< "${inventory}"
  while IFS= read -r entry; do
    [[ -z "${entry}" ]] && continue
    file="${entry%%	*}"
    doc_kind=$(printf '%s' "${entry}" | cut -f2)
    resource_checksum_is_secret_template "${file}" "${doc_kind}" && continue
    resource_checksum_warn_unmarked "${tree}" "${entry}"
  done <<< "${RESOURCE_CHECKSUM_UNMARKED}"
  log ""

  [[ "${found}" -eq 0 ]] && return 0

  resource_checksum_check_names "${tree}" "${inventory}" || return 1
  local names="${RESOURCE_CHECKSUM_NAMES}"

  local processed_keys=""
  local kind_lc marker old_name new_name hash tmp_doc doc_index doc_count counts_before

  # --- 2. Kinds in order-file sequence ---
  local kind
  while IFS= read -r kind; do
    kind="${kind%%#*}"
    kind="${kind## }"
    kind="${kind%% }"
    [[ -z "${kind}" ]] && continue
    kind_lc=$(printf '%s' "${kind}" | tr '[:upper:]' '[:lower:]')
    marker="-${kind_lc}-checksum"

    while IFS= read -r entry; do
      [[ -z "${entry}" ]] && continue
      file="${entry%%	*}"
      doc_kind=$(printf '%s' "${entry}" | cut -f2)
      old_name="${entry##*	}"
      [[ "${doc_kind}" != "${kind}" ]] && continue
      # Defensive; inventory entries are unique.
      case "${processed_keys}" in *"${file}	${old_name}"*) continue ;; esac
      # The inventory guarantees old_name ends "${marker}".

      # Hash the current document: earlier rewrites may have changed it.
      doc_count=$(yq ea '[.] | length' "${file}")
      doc_index=0
      while [[ "${doc_index}" -lt "${doc_count}" ]]; do
        doc_kind=$(DOC_INDEX="${doc_index}" yq ea 'select(document_index == (env(DOC_INDEX) | tonumber)) | .kind // ""' "${file}")
        doc_name=$(DOC_INDEX="${doc_index}" yq ea 'select(document_index == (env(DOC_INDEX) | tonumber)) | .metadata.name // ""' "${file}")
        if [[ "${doc_kind}" == "${kind}" && "${doc_name}" == "${old_name}" ]]; then
          break
        fi
        doc_index=$((doc_index + 1))
      done
      if [[ "${doc_index}" -ge "${doc_count}" ]]; then
        log_error "checksum_tree: inventoried ${kind} '${old_name}' no longer found in ${file#"${tree}"/}"
        return 1
      fi

      tmp_doc=$(mktemp)
      yq "select(di == ${doc_index})" "${file}" > "${tmp_doc}"
      hash=$(hash_base32 "${tmp_doc}" "${length}")
      rm -f "${tmp_doc}"
      new_name="${old_name%"${marker}"}-${hash}"

      log "Processing ${file#"${tree}"/}:"
      log "  ${old_name} -> ${new_name}"
      RESOURCE_CHECKSUM_TOTAL_RESOURCES=$((RESOURCE_CHECKSUM_TOTAL_RESOURCES + 1))
      processed_keys="${processed_keys}${file}	${old_name}
"
      counts_before=$(marked_name_counts "${tree}" "${names}")
      rewrite_name_refs "${tree}" "${old_name}" "${new_name}" || return 1
      verify_rename "${tree}" "${kind}" "${old_name}" "${new_name}" "${names}" "${counts_before}" || return 1
      log ""
    done <<< "${inventory}"
  done < "${order_file}"

  # --- 3. Fail on unprocessed marked resources ---
  local leftovers=0
  while IFS= read -r entry; do
    [[ -z "${entry}" ]] && continue
    file="${entry%%	*}"
    doc_kind=$(printf '%s' "${entry}" | cut -f2)
    old_name="${entry##*	}"
    case "${processed_keys}" in *"${file}	${old_name}"*) continue ;; esac
    log_error "  ${file#"${tree}"/}: ${doc_kind} '${old_name}' is checksum-marked but was never processed"
    log_error "  (kind missing from ${order_file}, or a marked Secret outside *.template.yaml)"
    leftovers=$((leftovers + 1))
  done <<< "${inventory}"
  if [[ "${leftovers}" -gt 0 ]]; then
    log_error "${leftovers} marked resource(s) left unprocessed."
    return 1
  fi
}
