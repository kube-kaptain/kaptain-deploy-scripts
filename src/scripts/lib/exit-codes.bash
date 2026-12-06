#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Every exit code these scripts choose, by name. A script of ours exits with
# one of these names and never with a bare number.
#
# We must never choose a code that a command we call exits with, or the cause
# of a failure cannot be told from its code. What the commands we call use:
#
#   1          kubectl, yq, age, find, the coreutils, and any command that
#              just fails
#   1, 2       grep, cmp, sort, awk, openssl, bash builtins
#   4          GNU sed
#   126, 127   the shell: not executable, not found
#   128 + N    killed by signal N: 137 is a kill or out of memory, 143 SIGTERM
#
# So 5 to 125 is all fair game for us. 42 is taken for our own side being
# broken, and the rest is for deployment failures. Only 43 to 70 are in use so
# far: a new one can go anywhere in 5 to 125 that is free, as long as the
# first and last names below still enclose them all.
#
# BEFORE A NEW TOOL IS CALLED from these scripts, find out which exit codes it
# uses, add it to the list above, and move any code of ours it collides with.
# They are not all as tame as the ones above: curl uses 42 and most of 1 to
# 99, rsync 1 to 35, jq 1 to 5, timeout 124 and 125, xargs 123 to 127.
#
# Two kinds of script here are not held to this, and exit with 1 and the like.
# The imported ones, which are shared with the build: they are listed in
# src/state/KaptainSharedScriptsFiles. And the plugins, ours or not, which say
# no with any failing exit. The script of ours that calls either turns its
# failure into a code from here.
#
# shellcheck disable=SC2034 # Names for the scripts that source this

# Our own side is broken, and only a bug gets there: a script called wrongly,
# a step run before the one it needs, a step run twice in one container, a
# run-platform step run on an environment. deploy reports it as an internal
# error and asks for it to be reported upstream.
EXIT_INTERNAL=42

# Deployment failures: the step decided to fail, having said why. deploy
# reports any code from the first of these to the last as a deployment error,
# and anything that is neither one of these nor 42 as unhandled.
EXIT_DEPLOYMENT_FIRST=43

# The tooling in the image is missing or the wrong version
EXIT_TOOLING_INVALID=43
# The notify, environment or container validation failed
EXIT_STARTUP_CHECKS_FAILED=44
# A directory the secrets are read from or written to is missing
EXIT_SECRETS_DIR_MISSING=46
# Secrets encrypted in more than one way, or in a way we do not know
EXIT_SECRET_SUFFIXES_INVALID=47
# No manifests at all, or nothing declared where something has to be
EXIT_NOTHING_DECLARED=48
# A secret could not be decrypted
EXIT_SECRETS_NOT_DECRYPTED=49
# A declared kind is not served by the cluster
EXIT_KIND_NOT_SERVED=50
# The manifest set is the wrong shape: a file that is not .yaml, several
# documents in one, a Pod declared by itself, a seed-and-compare marker in the
# wrong place, no own set, a prerequisite or postdeploy job where it cannot be,
# a file named as a job that is not one
EXIT_MANIFEST_SET_INVALID=51
# A CRD or Namespace where only a run-platform may bring one
EXIT_RUN_PLATFORM_ONLY_KIND=52
# A file naming what clean up never touches is wrong
EXIT_CLEAN_UP_EXCLUSIONS_INVALID=53
# A manifest could not be read
EXIT_MANIFEST_UNREADABLE=54
# The cluster rejected manifests in a dry-run
EXIT_DRY_RUN_REJECTED=55
# The cluster refused an apply or a create
EXIT_APPLY_REFUSED=56
# The cluster could not be read
EXIT_CLUSTER_UNREADABLE=57
# A compare hit a field owned by something else
EXIT_COMPARE_CONFLICT=58
# CRDs applied but not Established in time
EXIT_CRDS_NOT_ESTABLISHED=59
# A run-platform reapplied itself and was never replaced
EXIT_NEVER_REPLACED=60
# A prerequisite or postdeploy job failed
EXIT_JOB_FAILED=61
# Prerequisite or postdeploy jobs did not finish in time
EXIT_JOBS_TIMED_OUT=62
# The environment has something that cannot get better: a pod restarted, a
# job failed
EXIT_ENVIRONMENT_UNRECOVERABLE=63
# The environment was not stable in time
EXIT_ENVIRONMENT_NOT_STABLE=64
# Clean up could not remove something
EXIT_CLEAN_UP_FAILED=65
# A Job started by a self reapply had to reapply again
EXIT_REAPPLIED_AGAIN=66
# Token names refused by the validator
EXIT_TOKEN_NAMES_REFUSED=67
# Token substitution failed
EXIT_SUBSTITUTION_FAILED=68
# A Secret could not be given its checksum name, or another kind still carried
# the checksum marker the build should have replaced
EXIT_SECRET_CHECKSUMS_FAILED=69
# A key rotation could not be completed by hand: no key was entered, or the key
# entered is not the passphrase the image gives its own Secret
EXIT_KEY_ROTATION_FAILED=70

EXIT_DEPLOYMENT_LAST=70

# Not chosen by us: what a shell exits with on Ctrl+C (128 + SIGINT), which
# deploy keeps to when an operator interrupts it
EXIT_INTERRUPTED=130
