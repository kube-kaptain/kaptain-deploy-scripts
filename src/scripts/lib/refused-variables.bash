#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Shared by validate-environment and validate-container: the environment
# variables that change how bash itself runs every script, so that none of
# ours could be counted on to do what it says. Refused when they are in the
# environment at all. validate-environment applies this when the build runs it
# against an image, and validate-container in a deploy, where a manifest could
# have put one there.
#
# This catches a mistake, not an attack: by the time anything here runs, bash
# has already started this script the way the variables told it to.
# Sources: do not execute directly.

# Says each one that is in the environment, and sets REFUSED_VARIABLES to how
# many there were.
refuse_shell_changing_variables() {
  REFUSED_VARIABLES=0

  if [[ -n "${BASH_ENV+set}" ]]; then
    notify-error "BASH_ENV is set to '${BASH_ENV}' - bash would run that file at the start of every script"
    REFUSED_VARIABLES=$((REFUSED_VARIABLES + 1))
  fi

  # Set to nothing counts: bash and the tools go by whether it is there
  if [[ -n "${POSIXLY_CORRECT+set}" ]]; then
    notify-error "POSIXLY_CORRECT is set - bash and the GNU tools behave differently with it, and the scripts are not written for that"
    REFUSED_VARIABLES=$((REFUSED_VARIABLES + 1))
  fi

  # Every bash has these two as its own variables, so being set says nothing.
  # One that came in from the environment is exported (x), and only that one
  # gives its options to every script started from here.
  if [[ "${SHELLOPTS@a}" == *x* ]]; then
    notify-error "SHELLOPTS is in the environment - every script would start with the shell options it names, and xtrace among them would write secrets to the log"
    REFUSED_VARIABLES=$((REFUSED_VARIABLES + 1))
  fi

  if [[ "${BASHOPTS@a}" == *x* ]]; then
    notify-error "BASHOPTS is in the environment - every script would start with the shell options it names"
    REFUSED_VARIABLES=$((REFUSED_VARIABLES + 1))
  fi
}
