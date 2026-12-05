#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Who called: the name of the script that started this process, which the echo
# providers put on every line. Shared by log, the notify dispatchers and
# lib/log.bash, and it starts no process to find out.
# Sources: do not execute directly.

# Sets and exports NOTIFY_CALLER to the name of the script the parent process
# is running, or to UNKNOWN_CALLER when that cannot be read: a container's
# first process has no parent to ask.
#
# The parent's command line is read from /proc, its words each ended by a NUL.
# One run through an interpreter (bash /kd/bin/deploy) has the script as its
# second word, and anything else as its first.
find_notify_caller() {
  local command=""
  local script=""
  {
    IFS= read -r -d '' command
    IFS= read -r -d '' script
  } 2> /dev/null < "/proc/${PPID}/cmdline" || true
  if [[ "${command}" == *bash || "${command}" == *sh ]]; then
    NOTIFY_CALLER="${script##*/}"
  else
    NOTIFY_CALLER="${command##*/}"
  fi
  export NOTIFY_CALLER="${NOTIFY_CALLER:-UNKNOWN_CALLER}"
}
