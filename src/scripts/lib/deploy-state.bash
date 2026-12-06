#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Shared by the scripts that keep the deploy state: the ConfigMap
# <environment>-deploy-state, which claim-deploy and record-deploy-state write
# and which says what a deploy is doing and how the last one ended.

# A value as a JSON string
deploy_state_string() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '"%s"' "${value}"
}

# Make the ConfigMap, empty, as this environment's own: the way a deploy
# applies everything else, by server-side apply under this environment's field
# manager, so that it is plain whose it is. It is made with one label,
# kaptain.org/environment, because an apply that sets nothing leaves no owner
# behind. What the cluster said goes to the log given.
#
#   deploy_state_create <audit log>
deploy_state_create() {
  local audit_log="$1"
  local manifest="${RUN_BASE_PATH:-/kd}/work/deploy-state/configmap-deploy-state.yaml"
  mkdir -p "$(dirname "${manifest}")"
  # shellcheck disable=SC2154 # ENVIRONMENT set by final environment image build, validated by validate-environment
  cat > "${manifest}" << YAML
apiVersion: v1
kind: ConfigMap
metadata:
  name: ${ENVIRONMENT}-deploy-state
  labels:
    kaptain.org/environment: ${ENVIRONMENT}
YAML
  apply2 "${0##*/}" "${manifest}" >> "${audit_log}" 2>&1
}
