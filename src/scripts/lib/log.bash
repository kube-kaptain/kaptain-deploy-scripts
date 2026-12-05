#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Logging bridge: shared-scripts log interface → deploy notify-echo providers.

# shellcheck source=src/scripts/lib/notify-caller.bash
source "${RUN_BASE_PATH:-/kd}/bin/lib/notify-caller.bash"

log() { command log "$@"; }
log_error() { find_notify_caller; notify-error-echo "$@"; }
log_warning() { find_notify_caller; notify-warning-echo "$@"; }
