#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Copyright (c) 2025-2026 Kaptain contributors (Fred Cooke)
#
# Common test helper for BATS tests.

SCRIPTS_DIR="${SCRIPTS_DIR:-/kd/bin}"
FIXTURES_DIR="${FIXTURES_DIR:-/kd/fixtures}"

setup_test_dirs() {
  # Create base directories for RUN_BASE_PATH structure
  TEST_RUN_BASE=$(mktemp -d)
  TEST_MOUNT_BASE=$(mktemp -d)
  TEST_MOCK_BIN=$(mktemp -d)

  # Export paths that scripts use
  export RUN_BASE_PATH="${TEST_RUN_BASE}"
  export MOUNT_BASE_PATH="${TEST_MOUNT_BASE}"
  # Exported so a mock can delegate to another mock beside it
  export TEST_MOCK_BIN

  # Create required directory structure under RUN_BASE_PATH
  # Note: work subdirs (decrypted, manifests, audit, baseline) are created by scripts
  mkdir -p "${TEST_RUN_BASE}/secrets"
  mkdir -p "${TEST_RUN_BASE}/manifests"
  mkdir -p "${TEST_RUN_BASE}/work"

  # The scripts, where every one of them looks for its libraries, its plugins
  # and its data: bin under the base path, as /kd/bin is in an image
  ln -s "${SCRIPTS_DIR}" "${TEST_RUN_BASE}/bin"

  # Create required directory structure under MOUNT_BASE_PATH
  mkdir -p "${TEST_MOUNT_BASE}/secret"
  mkdir -p "${TEST_MOUNT_BASE}/configmap"

  # Put mock bin first on PATH so mocks take priority
  export PATH="${TEST_MOCK_BIN}:${SCRIPTS_DIR}:${PATH}"

  # k2, which the scripts call the cluster through, in every test: it takes the
  # caller off the front and hands the rest to whatever k the test has, so a
  # test's stand-in for k, or the standard one, answers for both. The real k2
  # checks nothing. This one does, so that a call with its caller forgotten, or
  # wrong, fails the test it is made in: the caller has to be the name of a
  # script of ours.
  cat > "${TEST_MOCK_BIN}/k2" << MOCK
#!/usr/bin/env bash
if [[ -z "\${1:-}" || ! -f "${SCRIPTS_DIR}/\$1" ]]; then
  echo "mock k2: '\${1:-}' is not the name of a script of ours, in: k2 \$*" >&2
  exit 42
fi
exec k "\${@:2}"
MOCK
  chmod +x "${TEST_MOCK_BIN}/k2"
}

teardown_test_dirs() {
  rm -rf "${TEST_RUN_BASE}" "${TEST_MOUNT_BASE}" "${TEST_MOCK_BIN}"
}

install_mock_k() {
  # Discovery for validate-manifests' kind pre-check. Defaults cover what the
  # fixtures declare; a test wanting more calls serve_discovery itself.
  serve_discovery /api/v1 ConfigMap Secret Service ServiceAccount Namespace
  serve_discovery /apis/apps/v1 Deployment StatefulSet DaemonSet
  serve_discovery /apis/batch/v1 Job CronJob
  serve_discovery /apis/apiextensions.k8s.io/v1 CustomResourceDefinition
  serve_api_resources

  cat > "${TEST_MOCK_BIN}/k-standard" << 'MOCK'
#!/usr/bin/env bash
# As the real k does before it runs anything: its audit file, written into a
# dir it takes to be there and does not look for. init makes that dir, so a
# step that calls k before its entry point has called init fails here as it
# would in a pod.
echo "$*" > "${RUN_BASE_PATH}/work/audit/kubectl/mock-k" || exit 1
echo "$@" >> "${RUN_BASE_PATH}/work/k-commands.log"

# Discovery: one file per served group/version, 404 for anything else
if [[ "$1" == "get" ]] && [[ "$2" == "--raw" ]]; then
  served_file="${RUN_BASE_PATH}/work/mock-k-discovery/${3//\//_}"
  if [[ ! -f "${served_file}" ]]; then
    echo "Error from server (NotFound): the server could not find the requested resource" >&2
    exit 1
  fi
  printf '{"kind":"APIResourceList","resources":['
  separator=""
  for served_kind in $(<"${served_file}"); do
    printf '%s{"name":"mocks","kind":"%s"}' "${separator}" "${served_kind}"
    separator=","
  done
  printf ']}\n'
  exit 0
fi

# get customresourcedefinition <name>: is it Established yet? Yes, unless a
# test said it takes some rounds of asking with crd_established_after
if [[ "$1" == "get" && "$2" == "customresourcedefinition" ]]; then
  rounds_file="${RUN_BASE_PATH}/work/mock-k-cluster/crd-rounds-$3"
  rounds_left=0
  if [[ -f "${rounds_file}" ]]; then
    rounds_left=$(<"${rounds_file}")
  fi
  if [[ "${rounds_left}" -gt 0 ]]; then
    echo "$((rounds_left - 1))" > "${rounds_file}"
    exit 0
  fi
  echo "True"
  exit 0
fi

# create: works unless a test said otherwise
if [[ "$1" == "create" && -f "${RUN_BASE_PATH}/work/mock-k-cluster/create-fails" ]]; then
  echo "Error from server (Forbidden): mocks is forbidden" >&2
  exit 1
fi

# get pods -o json: every pod a test has put in the namespace with live_pod,
# as the list kubectl answers with
if [[ "$*" == "get pods -o json" ]]; then
  if [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/pods-fails" ]]; then
    echo "Error from server (Forbidden): pods is forbidden" >&2
    exit 1
  fi
  printf '{"apiVersion":"v1","kind":"List","items":['
  separator=""
  for pod_file in "${RUN_BASE_PATH}/work/mock-k-cluster/pods"/*; do
    [[ -f "${pod_file}" ]] || continue
    printf '%s%s' "${separator}" "$(<"${pod_file}")"
    separator=","
  done
  printf ']}\n'
  exit 0
fi

# get deployments,statefulsets,daemonsets,jobs,pods -o json: what
# monitor-environment asks each round. A test describes the cluster as it is
# from some round on by putting one JSON object per file in a dir named for
# that round, mock-k-cluster/snapshot/<round>. Each ask gets the latest round
# described that is not after it. Nothing described is an empty namespace.
#
# get replicasets -o json: the ReplicaSet-* files of that same round, which it
# asks for only when a Deployment is part way through a rollout.
#
# A test makes the first sort of ask fail with a snapshot-fails file: every
# time if it is empty, or for as many asks as the number in it.
if [[ "$*" == "get replicasets -o json" ]]; then
  snapshots="${RUN_BASE_PATH}/work/mock-k-cluster/snapshot"
  asked=0
  if [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/snapshots-asked" ]]; then
    asked=$(<"${RUN_BASE_PATH}/work/mock-k-cluster/snapshots-asked")
  fi
  latest=0
  for round_dir in "${snapshots}"/*; do
    [[ -d "${round_dir}" ]] || continue
    round="$(basename "${round_dir}")"
    if [[ "${round}" -le "${asked}" && "${round}" -gt "${latest}" ]]; then
      latest="${round}"
    fi
  done
  printf '{"apiVersion":"v1","kind":"List","items":['
  separator=""
  for seen_file in "${snapshots}/${latest}"/ReplicaSet-*; do
    [[ -f "${seen_file}" ]] || continue
    printf '%s%s' "${separator}" "$(<"${seen_file}")"
    separator=","
  done
  printf ']}\n'
  exit 0
fi

if [[ "$*" == "get deployments,statefulsets,daemonsets,jobs,pods -o json" ]]; then
  snapshots="${RUN_BASE_PATH}/work/mock-k-cluster/snapshot"
  asked=1
  if [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/snapshots-asked" ]]; then
    asked=$(( $(<"${RUN_BASE_PATH}/work/mock-k-cluster/snapshots-asked") + 1 ))
  fi
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  echo "${asked}" > "${RUN_BASE_PATH}/work/mock-k-cluster/snapshots-asked"
  fails_file="${RUN_BASE_PATH}/work/mock-k-cluster/snapshot-fails"
  if [[ -f "${fails_file}" ]]; then
    fails_left=$(<"${fails_file}")
    if [[ -z "${fails_left}" || "${fails_left}" -gt 0 ]]; then
      if [[ -n "${fails_left}" ]]; then
        echo "$((fails_left - 1))" > "${fails_file}"
      fi
      echo "Error from server (Forbidden): deployments.apps is forbidden" >&2
      exit 1
    fi
  fi
  latest=0
  for round_dir in "${snapshots}"/*; do
    [[ -d "${round_dir}" ]] || continue
    round="$(basename "${round_dir}")"
    if [[ "${round}" -le "${asked}" && "${round}" -gt "${latest}" ]]; then
      latest="${round}"
    fi
  done
  printf '{"apiVersion":"v1","kind":"List","items":['
  separator=""
  for seen_file in "${snapshots}/${latest}"/*; do
    [[ -f "${seen_file}" ]] || continue
    printf '%s%s' "${separator}" "$(<"${seen_file}")"
    separator=","
  done
  printf ']}\n'
  exit 0
fi

# api-resources: what clean-up-preparation asks. Every kind the cluster
# serves, as kubectl lists them, and with --verbs=list,delete -o name the names
# of those that can be listed and deleted. Both are what serve_api_resources
# and also_serves have written. With api-resources-fails there it fails: every
# time if that file is empty, or for as many more asks as the number in it.
if [[ "$1" == "api-resources" ]]; then
  api_resources_fails="${RUN_BASE_PATH}/work/mock-k-cluster/api-resources-fails"
  if [[ -f "${api_resources_fails}" ]]; then
    fails_left="$(<"${api_resources_fails}")"
    if [[ -z "${fails_left}" || "${fails_left}" -gt 0 ]]; then
      if [[ -n "${fails_left}" ]]; then
        echo "$(( fails_left - 1 ))" > "${api_resources_fails}"
      fi
      echo "error: unable to retrieve the complete list of server APIs" >&2
      exit 1
    fi
  fi
  if [[ "$*" == *"-o name"* ]]; then
    cat "${RUN_BASE_PATH}/work/mock-k-cluster/api-resources-deletable"
  else
    cat "${RUN_BASE_PATH}/work/mock-k-cluster/api-resources"
  fi
  exit 0
fi

# get <kind>,<kind>,... -o json: everything in the namespace, which is what a
# test put in mock-k-cluster/namespace, one JSON object to a file. What
# clean-up-namespaced asks; the stability check's own ask is answered above.
#
# As kubectl does, it leaves managedFields out of every object unless asked
# with --show-managed-fields. A script that forgets to ask sees no field
# manager on anything, here as on a real cluster.
if [[ "$1" == "get" && "$2" == *","* && "$3 $4" == "-o json" ]]; then
  if [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/namespace-fails" ]]; then
    echo "Error from server (Forbidden): cannot list resource in the namespace" >&2
    exit 1
  fi
  printf '{"apiVersion":"v1","kind":"List","items":['
  separator=""
  for live_file in "${RUN_BASE_PATH}/work/mock-k-cluster/namespace"/*; do
    [[ -f "${live_file}" ]] || continue
    live_object="$(<"${live_file}")"
    if [[ " $* " != *" --show-managed-fields "* ]]; then
      live_object=$(sed -E 's/,"managedFields":\[[^]]*\]//' <<< "${live_object}")
    fi
    printf '%s%s' "${separator}" "${live_object}"
    separator=","
  done
  printf ']}\n'
  exit 0
fi

# get persistentvolume <name> -o json: a volume a test put in
# mock-k-cluster/volumes, or NotFound
if [[ "$1" == "get" && "$2" == "persistentvolume" ]]; then
  if [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/volumes/$3" ]]; then
    cat "${RUN_BASE_PATH}/work/mock-k-cluster/volumes/$3"
    exit 0
  fi
  echo "Error from server (NotFound): persistentvolumes \"$3\" not found" >&2
  exit 1
fi

# delete <resource>/<name> ...: each one goes, unless a test said otherwise:
#
#   delete-fails/<name>              will not go, whatever kind it is
#   delete-fails/<resource>/<name>   will not go, that one kind of it only
#   delete-gone/<name>               has gone already: a failure as kubectl has
#                                    it, and nothing said and no failure when
#                                    asked with --ignore-not-found
#   delete-errors                    the delete fails though everything goes
#
# What will not go stays in mock-k-cluster/namespace, and the rest is taken out
# of it, so the get below finds what is still there.
if [[ "$1" == "delete" ]]; then
  cluster="${RUN_BASE_PATH}/work/mock-k-cluster"
  delete_status=0
  for target in "${@:2}"; do
    [[ "${target}" == */* ]] || continue
    resource="${target%%/*}"
    name="${target#*/}"
    if [[ -f "${cluster}/delete-fails/${name}" || -f "${cluster}/delete-fails/${resource}/${name}" ]]; then
      echo "error: timed out waiting for the condition on ${resource}/${name}" >&2
      delete_status=1
      continue
    fi
    if [[ -f "${cluster}/delete-gone/${name}" && " $* " != *" --ignore-not-found "* ]]; then
      echo "Error from server (NotFound): ${resource} \"${name}\" not found" >&2
      delete_status=1
    elif [[ ! -f "${cluster}/delete-gone/${name}" ]]; then
      echo "${resource} \"${name}\" deleted"
    fi
    # Gone from the namespace: the file is <Kind>-<apiVersion>-<name>, and the
    # resource name begins with the kind in lower case and an s
    for live_file in "${cluster}/namespace"/*; do
      [[ -f "${live_file}" ]] || continue
      file_name="${live_file##*/}"
      file_kind="${file_name%%-*}"
      file_rest="${file_name#*-}"
      if [[ "${file_rest#*-}" == "${name}" && "${resource%%.*}" == "${file_kind,,}s" ]]; then
        rm "${live_file}"
      fi
    done
  done
  if [[ -f "${cluster}/delete-errors" ]]; then
    echo "error: something went wrong after everything was removed" >&2
    delete_status=1
  fi
  exit "${delete_status}"
fi

# get <resource>/<name> ... --ignore-not-found -o json: which of them are still
# in mock-k-cluster/namespace. As kubectl answers: nothing at all for none, the
# thing itself for one and a list for more. still-there-fails makes it fail.
if [[ "$1" == "get" && "$2" == */* && " $* " == *" --ignore-not-found "* ]]; then
  cluster="${RUN_BASE_PATH}/work/mock-k-cluster"
  if [[ -f "${cluster}/still-there-fails" ]]; then
    echo "Error from server (Forbidden): cannot get resource in the namespace" >&2
    exit 1
  fi
  found=()
  for target in "${@:2}"; do
    [[ "${target}" == */* ]] || continue
    resource="${target%%/*}"
    name="${target#*/}"
    for live_file in "${cluster}/namespace"/*; do
      [[ -f "${live_file}" ]] || continue
      file_name="${live_file##*/}"
      file_kind="${file_name%%-*}"
      file_rest="${file_name#*-}"
      if [[ "${file_rest#*-}" == "${name}" && "${resource%%.*}" == "${file_kind,,}s" ]]; then
        found+=("$(<"${live_file}")")
      fi
    done
  done
  if [[ ${#found[@]} -eq 1 ]]; then
    printf '%s\n' "${found[0]}"
  elif [[ ${#found[@]} -gt 1 ]]; then
    printf '{"apiVersion":"v1","kind":"List","items":['
    separator=""
    for object in "${found[@]}"; do
      printf '%s%s' "${separator}" "${object}"
      separator=","
    done
    printf ']}\n'
  fi
  exit 0
fi

# The deploy state ConfigMap, which claim-deploy reads and writes and
# record-deploy-state writes. It is in the fake cluster when a test put a
# document there with deploy_state_holds, when its manifest
# configmap-deploy-state.yaml has been applied, or when a test said it already
# was by putting configmaps/<name> in the cluster.
deploy_state_documents="${RUN_BASE_PATH}/work/mock-k-cluster/configmap-documents"
deploy_state_is_there() {
  [[ -f "${deploy_state_documents}/$1" ]] \
    || [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/configmaps/$1" ]] \
    || ls "${RUN_BASE_PATH}/work/mock-k-cluster/"*_configmap-deploy-state.yaml > /dev/null 2>&1
}

# get configmap <name> -o json: the document a test put there, an empty one
# when it is there with nothing said of what it holds, or NotFound. Forbidden
# when a test said gets fail. A test can have the document change after it has
# been read a number of times, with deploy_state_then.
if [[ "$1" == "get" && "$2" == "configmap" && "$*" == *"-o json"* ]]; then
  if [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/get-fails" ]]; then
    echo "Error from server (Forbidden): configmaps \"$3\" is forbidden" >&2
    exit 1
  fi
  if [[ -f "${deploy_state_documents}/$3.reads-left" ]]; then
    reads_left=$(<"${deploy_state_documents}/$3.reads-left")
    if [[ "${reads_left}" -gt 0 ]]; then
      echo "$((reads_left - 1))" > "${deploy_state_documents}/$3.reads-left"
    else
      mv "${deploy_state_documents}/$3.then" "${deploy_state_documents}/$3"
      rm "${deploy_state_documents}/$3.reads-left"
    fi
  fi
  if [[ -f "${deploy_state_documents}/$3" ]]; then
    cat "${deploy_state_documents}/$3"
    exit 0
  fi
  if deploy_state_is_there "$3"; then
    echo "{\"apiVersion\":\"v1\",\"kind\":\"ConfigMap\",\"metadata\":{\"name\":\"$3\",\"resourceVersion\":\"1\"}}"
    exit 0
  fi
  echo "Error from server (NotFound): configmaps \"$3\" not found" >&2
  exit 1
fi

# patch configmap <name>: NotFound until the ConfigMap is there, then it works.
# Forbidden when a test said patches fail. A patch that carries a
# resourceVersion is refused as a real API server refuses a stale one, for as
# many times as a test said with deploy_state_claim_is_refused.
if [[ "$1" == "patch" && "$2" == "configmap" ]]; then
  if [[ -f "${RUN_BASE_PATH}/work/mock-k-cluster/patch-fails" ]]; then
    echo "Error from server (Forbidden): configmaps \"$3\" is forbidden" >&2
    exit 1
  fi
  if ! deploy_state_is_there "$3"; then
    echo "Error from server (NotFound): configmaps \"$3\" not found" >&2
    exit 1
  fi
  if [[ "$*" == *'"resourceVersion"'* && -f "${RUN_BASE_PATH}/work/mock-k-cluster/patch-conflicts" ]]; then
    conflicts_left=$(<"${RUN_BASE_PATH}/work/mock-k-cluster/patch-conflicts")
    if [[ "${conflicts_left}" -gt 0 ]]; then
      echo "$((conflicts_left - 1))" > "${RUN_BASE_PATH}/work/mock-k-cluster/patch-conflicts"
      echo "Error from server (Conflict): Operation cannot be fulfilled on configmaps \"$3\": the object has been modified; please apply your changes to the latest version and try again" >&2
      exit 1
    fi
  fi
  echo "configmap/$3 patched"
  exit 0
fi

# Return empty for jsonpath queries (oci-images)
if [[ "$*" == *"-o jsonpath"* ]] || [[ "$*" == *"-o go-template"* ]]; then
  exit 0
fi

# A small fake cluster for the scripts that compare a set with the cluster and
# reapply it. An object is kept under the path of the manifest that declares
# it, which is how those scripts address it too (get -f, apply -f). Tests put
# objects in with cluster_holds and cluster_would_make.
cluster="${RUN_BASE_PATH}/work/mock-k-cluster"
manifest=""
previous=""
for argument in "$@"; do
  if [[ "${previous}" == "-f" ]]; then
    manifest="${argument%/}"
  fi
  previous="${argument}"
done
held="${cluster}/${manifest//\//_}"

# get -f <manifest> -o json: the live object as JSON, at resourceVersion 7, or
# NotFound
if [[ "$1" == "get" && "$*" == *"-o json"* && -n "${manifest}" ]]; then
  if [[ -f "${cluster}/get-fails" ]]; then
    echo "Error from server (Forbidden): mocks is forbidden" >&2
    exit 1
  fi
  if [[ -f "${held}" ]]; then
    yq -o=json '.metadata.resourceVersion = "7"' "${held}"
    exit 0
  fi
  echo "Error from server (NotFound): mocks \"$(basename "${manifest}")\" not found" >&2
  exit 1
fi

# get -f <manifest> -o yaml or -o name: the live object, or NotFound
if [[ "$1" == "get" && ("$*" == *"-o yaml"* || "$*" == *"-o name"*) && -n "${manifest}" ]]; then
  if [[ -f "${cluster}/get-fails" ]]; then
    echo "Error from server (Forbidden): mocks is forbidden" >&2
    exit 1
  fi
  # A Job a test has said disappears once applied
  if [[ -f "${held}" && -f "${held}.gone" ]]; then
    echo "Error from server (NotFound): jobs.batch \"$(basename "${manifest}")\" not found" >&2
    exit 1
  fi
  if [[ -f "${held}" ]]; then
    cat "${held}"
    # A Job a test has given an ending with job_ends: its status, once it has
    # been asked about as many times as the test said it takes
    if [[ -f "${held}.status" ]]; then
      rounds_left=$(<"${held}.status-rounds")
      if [[ "${rounds_left}" -gt 0 ]]; then
        echo "$((rounds_left - 1))" > "${held}.status-rounds"
      else
        cat "${held}.status"
      fi
    fi
    exit 0
  fi
  echo "Error from server (NotFound): mocks \"$(basename "${manifest}")\" not found" >&2
  exit 1
fi

# apply --dry-run=server -f <file> [-f <file> ...], asking for nothing back:
# validation, of one file or of many in the one call. As kubectl does it: every
# file is tried, each that passes gets a line on stdout naming its object (kind
# in lower case, a dot and its API group if it has one, a slash and its name),
# each that a test said is refused, with dry_run_refuses, gets a line on stderr
# and none on stdout, and the call fails if any was refused.
if [[ "$1" == "apply" && "$*" == *"--dry-run=server"* && "$*" != *" -o "* && "$*" != *" -R "* && -f "${manifest}" ]]; then
  refused_any=false
  previous=""
  for argument in "$@"; do
    if [[ "${previous}" == "-f" ]]; then
      IFS='|' read -r kind api_version name <<< "$(yq '[.kind // "", .apiVersion // "", .metadata.name // ""] | join("|")' "${argument}")"
      object="${kind,,}"
      if [[ "${api_version}" == */* ]]; then
        object+=".${api_version%%/*}"
      fi
      object+="/${name}"
      if [[ -f "${cluster}/dry-run-refuses" ]] && grep -qxF -- "${argument}" "${cluster}/dry-run-refuses"; then
        echo "Error from server (Invalid): ${kind} \"${name}\" is invalid: spec: Invalid value: refused for the test" >&2
        refused_any=true
      else
        echo "${object} serverside-applied (server dry run)"
      fi
    fi
    previous="${argument}"
  done
  if [[ "${refused_any}" == "true" ]]; then
    exit 1
  fi
  exit 0
fi

# apply --dry-run=server ... -o yaml: what the object would become. The
# manifest itself unless a test said otherwise.
if [[ "$1" == "apply" && "$*" == *"--dry-run=server"* && "$*" == *"-o yaml"* ]]; then
  # As kubectl words a field manager conflict, advice and all
  if [[ -f "${cluster}/dry-run-fails" ]]; then
    {
      echo "error: Apply failed with 1 conflict: conflict with \"someone-else\" using apps/v1: .spec.replicas"
      echo "Please review the fields above--they currently have other managers. Here"
      echo "are the ways you can resolve this warning:"
      echo "* If you intend to manage all of these fields, please re-run the apply"
      echo "  command with the \`--force-conflicts\` flag."
    } >&2
    exit 1
  fi
  # Any other refusal
  if [[ -f "${cluster}/dry-run-invalid-fails" ]]; then
    echo "The mocks \"$(basename "${manifest}")\" is invalid: spec: Invalid value: field is immutable" >&2
    exit 1
  fi
  if [[ -f "${held}.wanted" ]]; then
    cat "${held}.wanted"
  else
    cat "${manifest}"
  fi
  exit 0
fi

# A real apply puts every manifest it is given into the cluster, and writes
# each file it applied to applied-files.log, so a test can tell what an apply
# of a dir did and did not take in
if [[ "$1" == "apply" && "$*" != *"--dry-run"* && -n "${manifest}" ]]; then
  if [[ -f "${cluster}/apply-fails" ]]; then
    echo "Apply failed with 1 conflict: conflict with \"someone-else\"" >&2
    exit 1
  fi
  mkdir -p "${cluster}"
  if [[ -d "${manifest}" ]]; then
    while IFS= read -r applied; do
      cp "${applied}" "${cluster}/${applied//\//_}"
      echo "${applied}" >> "${cluster}/applied-files.log"
    done < <(find "${manifest}" -type f -name '*.yaml' | LC_ALL=C sort)
  elif [[ -f "${manifest}" ]]; then
    # One that carries a resourceVersion is conditional on it. It is refused
    # as a real API server refuses a stale one for as many times as a test
    # said with cluster_refuses_stale_apply, and each refusal is when whatever
    # wrote to the object in between shows: cluster_holds_after_refusal
    at_version=$(yq '.metadata.resourceVersion // ""' "${manifest}")
    if [[ -n "${at_version}" && -f "${cluster}/apply-stale" ]]; then
      stale_left=$(<"${cluster}/apply-stale")
      if [[ "${stale_left}" -gt 0 ]]; then
        echo "$((stale_left - 1))" > "${cluster}/apply-stale"
        if [[ -f "${held}.after-refusal" ]]; then
          mv "${held}.after-refusal" "${held}"
        fi
        echo "error: Operation cannot be fulfilled on mocks \"$(basename "${manifest}")\": the object has been modified; please apply your changes to the latest version and try again" >&2
        exit 1
      fi
    fi
    yq 'del(.metadata.resourceVersion)' "${manifest}" > "${held}"
    echo "${manifest}${at_version:+ at version ${at_version}}" >> "${cluster}/applied-files.log"
    # -o json: the object as it is after the apply
    if [[ "$*" == *"-o json"* ]]; then
      yq -o=json '.metadata.resourceVersion = "8"' "${held}"
      exit 0
    fi
  fi
fi

echo "mock: $*"
MOCK
  chmod +x "${TEST_MOCK_BIN}/k-standard"
  cp "${TEST_MOCK_BIN}/k-standard" "${TEST_MOCK_BIN}/k"
}

# Where the mock k's fake cluster keeps the object a manifest declares
cluster_path() {
  local manifest="$1"
  printf '%s/work/mock-k-cluster/%s' "${RUN_BASE_PATH}" "${manifest//\//_}"
}

# Put an object in the fake cluster as the live form of a manifest. With no
# document it is the manifest as written, which is what the cluster holds
# straight after that manifest was applied.
cluster_holds() {
  local manifest="$1"
  local document="${2:-$1}"
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  cp "${document}" "$(cluster_path "${manifest}")"
}

# Have the next applies that carry a resourceVersion refused as stale: so many
# of them, then they go through
cluster_refuses_stale_apply() {
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  echo "$1" > "${RUN_BASE_PATH}/work/mock-k-cluster/apply-stale"
}

# What the cluster holds for a manifest once an apply of it has been refused
# as stale: the object as whatever wrote to it in between left it
cluster_holds_after_refusal() {
  local manifest="$1"
  local document="$2"
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  cp "${document}" "$(cluster_path "${manifest}").after-refusal"
}

# Every file the fake cluster was given by a real apply, in order, one a line.
# One applied on condition of a resourceVersion says so: "<file> at version 7"
applied_files() {
  cat "${RUN_BASE_PATH}/work/mock-k-cluster/applied-files.log"
}

# Say what a dry-run of a manifest answers, when it is not just the manifest:
# the object as it would be, with whatever other managers own still on it
cluster_would_make() {
  local manifest="$1"
  local document="$2"
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  cp "${document}" "$(cluster_path "${manifest}").wanted"
}

# Put a pod in the fake cluster's namespace: its name, the one label it carries
# (key=value, or none), its phase, then the restart count of each of its
# containers. Its uid is uid-of-<name>. A count written init:<n> is an init container's. No counts at all
# is a pod with no container statuses yet. LIVE_POD_DELETING=true in front
# makes it one that is being deleted.
live_pod() {
  local name="$1"
  local label="$2"
  local phase="$3"
  shift 3

  local labels=""
  if [[ "${label}" != "none" ]]; then
    labels=",\"labels\":{\"${label%%=*}\":\"${label#*=}\"}"
  fi

  local deleting=""
  if [[ "${LIVE_POD_DELETING:-false}" == "true" ]]; then
    deleting=',"deletionTimestamp":"2026-11-23T00:00:00Z"'
  fi

  local containers=""
  local init_containers=""
  local count
  for count in "$@"; do
    if [[ "${count}" == init:* ]]; then
      init_containers+="${init_containers:+,}{\"name\":\"init\",\"restartCount\":${count#init:}}"
    else
      containers+="${containers:+,}{\"name\":\"main\",\"restartCount\":${count}}"
    fi
  done

  local statuses=""
  if [[ -n "${init_containers}" ]]; then
    statuses+=",\"initContainerStatuses\":[${init_containers}]"
  fi
  if [[ -n "${containers}" ]]; then
    statuses+=",\"containerStatuses\":[${containers}]"
  fi

  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster/pods"
  printf '{"metadata":{"name":"%s","uid":"uid-of-%s"%s%s},"status":{"phase":"%s"%s}}' \
    "${name}" "${name}" "${labels}" "${deleting}" "${phase}" "${statuses}" \
    > "${RUN_BASE_PATH}/work/mock-k-cluster/pods/${name}"
}

# Make one kind of call to the fake cluster fail: get, pods, dry-run,
# dry-run-invalid, apply or create. pods is the read of the namespace's pods.
# Both dry-run kinds are the one that asks for the result
# (-o yaml): dry-run is refused as a field manager conflict, dry-run-invalid
# for another reason. install_mock_k_failing_dry_run rejects every dry-run.
cluster_fails() {
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  touch "${RUN_BASE_PATH}/work/mock-k-cluster/$1-fails"
}

# Give a Job an ending, for once its manifest has been applied: Complete or
# Failed, after it has been asked about that many times and found still
# running (none unless said). A Failed one says BackoffLimitExceeded.
job_ends() {
  local manifest="$1"
  local ending="$2"
  local rounds="${3:-0}"
  local held
  held="$(cluster_path "${manifest}")"
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  echo "${rounds}" > "${held}.status-rounds"
  {
    echo "status:"
    echo "  conditions:"
    echo "    - type: ${ending}"
    echo "      status: \"True\""
    if [[ "${ending}" == "Failed" ]]; then
      echo "      reason: BackoffLimitExceeded"
      echo "      message: Job has reached the specified backoff limit"
    fi
  } > "${held}.status"
}

# Make a Job disappear once applied, as its ttlSecondsAfterFinished would
job_vanishes() {
  local manifest="$1"
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  touch "$(cluster_path "${manifest}").gone"
}

# Make a CRD answer "not Established yet" for that many rounds of asking
crd_established_after() {
  local name="$1"
  local rounds="$2"
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  echo "${rounds}" > "${RUN_BASE_PATH}/work/mock-k-cluster/crd-rounds-${name}"
}

# The script a run-platform build generates for a child that brings a role
# binding in its own namespace. This one records how it was called, in
# work/role-binding-commands.log, and refuses if a test asked it to with
# child_role_binding_script_refuses. It also records, in
# work/role-binding-order.log, how many calls k had taken by then, so a test
# can tell what it came before and after.
install_child_role_binding_script() {
  local child="$1"
  cat > "${TEST_MOCK_BIN}/k-${child}-role-binding-only" << MOCK
#!/usr/bin/env bash
echo "k-${child}-role-binding-only \$*" >> "\${RUN_BASE_PATH}/work/role-binding-commands.log"
k_calls=0
if [[ -f "\${RUN_BASE_PATH}/work/k-commands.log" ]]; then
  k_calls=\$(wc -l < "\${RUN_BASE_PATH}/work/k-commands.log")
fi
echo "\$((k_calls)) \$*" >> "\${RUN_BASE_PATH}/work/role-binding-order.log"
if [[ -f "\${RUN_BASE_PATH}/work/role-binding-refused-${child}" ]]; then
  echo "refused: \$*" >&2
  exit 1
fi
echo "mock: k-${child}-role-binding-only \$*"
MOCK
  chmod +x "${TEST_MOCK_BIN}/k-${child}-role-binding-only"
}

child_role_binding_script_refuses() {
  touch "${RUN_BASE_PATH}/work/role-binding-refused-$1"
}

# Have the fake cluster refuse one manifest file whenever it is dry-run for
# validation, by itself or among others, and pass the rest
dry_run_refuses() {
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  echo "$1" >> "${RUN_BASE_PATH}/work/mock-k-cluster/dry-run-refuses"
}

# Every dry-run is rejected, everything else behaves as the standard mock does.
# Needs install_mock_k first, for the discovery the kind pre-check reads.
install_mock_k_failing_dry_run() {
  cat > "${TEST_MOCK_BIN}/k" << 'MOCK'
#!/usr/bin/env bash
if [[ "$*" == *"--dry-run"* ]]; then
  echo "$@" >> "${RUN_BASE_PATH}/work/k-commands.log"
  echo "validation error" >&2
  exit 1
fi
exec "${TEST_MOCK_BIN}/k-standard" "$@"
MOCK
  chmod +x "${TEST_MOCK_BIN}/k"
}

# What the cluster answers api-resources with: a fair spread of kinds, as
# kubectl prints them, short names missing where a kind has none. tokenreviews
# is the one that cannot be listed and deleted.
serve_api_resources() {
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  cat > "${RUN_BASE_PATH}/work/mock-k-cluster/api-resources" << 'RESOURCES'
configmaps                  cm         v1                             true    ConfigMap
endpoints                   ep         v1                             true    Endpoints
events                      ev         v1                             true    Event
namespaces                  ns         v1                             false   Namespace
nodes                       no         v1                             false   Node
persistentvolumeclaims      pvc        v1                             true    PersistentVolumeClaim
persistentvolumes           pv         v1                             false   PersistentVolume
pods                        po         v1                             true    Pod
secrets                                v1                             true    Secret
serviceaccounts             sa         v1                             true    ServiceAccount
services                    svc        v1                             true    Service
customresourcedefinitions   crd,crds   apiextensions.k8s.io/v1        false   CustomResourceDefinition
daemonsets                  ds         apps/v1                        true    DaemonSet
deployments                 deploy     apps/v1                        true    Deployment
replicasets                 rs         apps/v1                        true    ReplicaSet
statefulsets                sts        apps/v1                        true    StatefulSet
tokenreviews                           authentication.k8s.io/v1       false   TokenReview
cronjobs                    cj         batch/v1                       true    CronJob
jobs                                   batch/v1                       true    Job
leases                                 coordination.k8s.io/v1         true    Lease
endpointslices                         discovery.k8s.io/v1            true    EndpointSlice
events                      ev         events.k8s.io/v1               true    Event
ingresses                   ing        networking.k8s.io/v1           true    Ingress
clusterrolebindings                    rbac.authorization.k8s.io/v1   false   ClusterRoleBinding
clusterroles                           rbac.authorization.k8s.io/v1   false   ClusterRole
rolebindings                           rbac.authorization.k8s.io/v1   true    RoleBinding
roles                                  rbac.authorization.k8s.io/v1   true    Role
RESOURCES
  printf '%s\n' configmaps endpoints events namespaces nodes persistentvolumeclaims persistentvolumes pods secrets \
    serviceaccounts services customresourcedefinitions.apiextensions.k8s.io daemonsets.apps deployments.apps \
    replicasets.apps statefulsets.apps cronjobs.batch jobs.batch leases.coordination.k8s.io \
    endpointslices.discovery.k8s.io events.events.k8s.io ingresses.networking.k8s.io \
    clusterrolebindings.rbac.authorization.k8s.io clusterroles.rbac.authorization.k8s.io \
    rolebindings.rbac.authorization.k8s.io roles.rbac.authorization.k8s.io \
    > "${RUN_BASE_PATH}/work/mock-k-cluster/api-resources-deletable"
}

# One more kind the cluster serves: its resource name, its apiVersion, whether
# it is namespaced (true or false) and its kind. It can be listed and deleted
# unless ALSO_SERVED_DELETABLE=false is in front.
also_serves() {
  local name="$1"
  local api_version="$2"
  local namespaced="$3"
  local kind="$4"
  printf '%s   %s   %s   %s\n' "${name}" "${api_version}" "${namespaced}" "${kind}" >> "${RUN_BASE_PATH}/work/mock-k-cluster/api-resources"
  if [[ "${ALSO_SERVED_DELETABLE:-true}" == "true" ]]; then
    local group=""
    if [[ "${api_version}" == */* ]]; then
      group=".${api_version%%/*}"
    fi
    echo "${name}${group}" >> "${RUN_BASE_PATH}/work/mock-k-cluster/api-resources-deletable"
  fi
}

# Make a group/version answer discovery with the given kinds. Path is as the
# API serves it: /api/v1 for core, /apis/<group>/<version> for the rest.
serve_discovery() {
  local path="$1"
  shift
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-discovery"
  printf '%s\n' "$*" > "${RUN_BASE_PATH}/work/mock-k-discovery/${path//\//_}"
}

install_mock_kubectl() {
  cat > "${TEST_MOCK_BIN}/kubectl" << 'MOCK'
#!/usr/bin/env bash
echo "$@" >> "${RUN_BASE_PATH}/work/kubectl-commands.log"
echo "mock: $*"
MOCK
  chmod +x "${TEST_MOCK_BIN}/kubectl"
}

install_mock_notify() {
  # Mock notify-info
  cat > "${TEST_MOCK_BIN}/notify-info" << 'MOCK'
#!/usr/bin/env bash
echo "INFO: $*" >> "${RUN_BASE_PATH}/work/notifications.log"
echo "INFO: $*"
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-info"

  # Mock notify-error
  cat > "${TEST_MOCK_BIN}/notify-error" << 'MOCK'
#!/usr/bin/env bash
echo "ERROR: $*" >> "${RUN_BASE_PATH}/work/notifications.log"
echo "ERROR: $*" >&2
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-error"

  # Mock notify-warning
  cat > "${TEST_MOCK_BIN}/notify-warning" << 'MOCK'
#!/usr/bin/env bash
echo "WARNING: $*" >> "${RUN_BASE_PATH}/work/notifications.log"
echo "WARNING: $*" >&2
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-warning"

  # Mock notify-success
  cat > "${TEST_MOCK_BIN}/notify-success" << 'MOCK'
#!/usr/bin/env bash
echo "SUCCESS: $*" >> "${RUN_BASE_PATH}/work/notifications.log"
echo "SUCCESS: $*"
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-success"

  # Mock notify-failure
  cat > "${TEST_MOCK_BIN}/notify-failure" << 'MOCK'
#!/usr/bin/env bash
echo "FAILURE: $*" >> "${RUN_BASE_PATH}/work/notifications.log"
echo "FAILURE: $*" >&2
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-failure"

  # Mock log
  cat > "${TEST_MOCK_BIN}/log" << 'MOCK'
#!/usr/bin/env bash
echo "LOG: $*" >> "${RUN_BASE_PATH}/work/container.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/log"
}

install_mock_sleep() {
  # Mock sleep: real sleep for 1s only, instant return for >=2s
  local real_sleep
  real_sleep="$(which sleep)"
  cat > "${TEST_MOCK_BIN}/sleep" << MOCK
#!/usr/bin/env bash
arg="\${1:-0}"
int="\${arg%%.*}"
if [[ "\${int}" -ge 2 ]] 2>/dev/null; then
  exit 0
fi
exec "${real_sleep}" "\$@"
MOCK
  chmod +x "${TEST_MOCK_BIN}/sleep"
}

# A date that answers "seconds since the epoch" (date -u +%s) with whatever a
# test last said the time is. Anything else goes to the real date.
install_mock_clock() {
  local real_date
  real_date="$(command -v date)"
  cat > "${TEST_MOCK_BIN}/date" << MOCK
#!/usr/bin/env bash
if [[ "\$*" == "-u +%s" && -f "\${RUN_BASE_PATH}/work/mock-clock" ]]; then
  cat "\${RUN_BASE_PATH}/work/mock-clock"
  exit 0
fi
exec "${real_date}" "\$@"
MOCK
  chmod +x "${TEST_MOCK_BIN}/date"
}

clock_reads() {
  echo "$1" > "${RUN_BASE_PATH}/work/mock-clock"
}

# A sleep that takes no time at all, writes down how long it was asked for in
# work/sleeps.log, and moves the mock clock on by that much. Needs
# install_mock_clock and a clock_reads first.
install_mock_sleep_that_moves_the_clock() {
  cat > "${TEST_MOCK_BIN}/sleep" << 'MOCK'
#!/usr/bin/env bash
echo "$1" >> "${RUN_BASE_PATH}/work/sleeps.log"
echo "$(( $(<"${RUN_BASE_PATH}/work/mock-clock") + $1 ))" > "${RUN_BASE_PATH}/work/mock-clock"
MOCK
  chmod +x "${TEST_MOCK_BIN}/sleep"
}

install_mock_sleep_killer() {
  # Mock sleep that kills parent for >=2s - for breaking infinite loops
  local real_sleep
  real_sleep="$(which sleep)"
  cat > "${TEST_MOCK_BIN}/sleep" << MOCK
#!/usr/bin/env bash
arg="\${1:-0}"
int="\${arg%%.*}"
if [[ "\${int}" -ge 2 ]] 2>/dev/null; then
  kill -KILL "\$PPID" 2>/dev/null
  exit 0
fi
exec "${real_sleep}" "\$@"
MOCK
  chmod +x "${TEST_MOCK_BIN}/sleep"
}

install_mock_interruptible_sleep() {
  # Override interruptible_sleep function - returns immediately
  interruptible_sleep() {
    return 0
  }
  export -f interruptible_sleep
}

install_mock_interruptible_sleep_killer() {
  # Override interruptible_sleep to kill process - for breaking infinite loops
  interruptible_sleep() {
    kill -KILL $$ 2>/dev/null
  }
  export -f interruptible_sleep
}

install_mock_validate_container() {
  cat > "${TEST_MOCK_BIN}/validate-container" << 'MOCK'
#!/usr/bin/env bash
# Mock validation - always passes
exit 0
MOCK
  chmod +x "${TEST_MOCK_BIN}/validate-container"
}

install_mock_validate_token_styles() {
  cat > "${TEST_MOCK_BIN}/validate_token_styles" << 'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
  chmod +x "${TEST_MOCK_BIN}/validate_token_styles"
}

install_mock_scan_images() {
  cat > "${TEST_MOCK_BIN}/scan-images" << 'MOCK'
#!/usr/bin/env bash
label="$1"
output_dir="${RUN_BASE_PATH}/work/baseline/oci-images"
mkdir -p "${output_dir}"
touch "${output_dir}/oci-images-${label}-unsorted"
touch "${output_dir}/oci-images-${label}-sorted"
MOCK
  chmod +x "${TEST_MOCK_BIN}/scan-images"
}

# A monitor-environment that finds the environment stable at once, or exits
# with the code given: 63 unrecoverable, 64 out of time, anything else for the
# script itself going wrong
install_mock_monitor_environment() {
  local exit_code="${1:-0}"
  cat > "${TEST_MOCK_BIN}/monitor-environment" << MOCK
#!/usr/bin/env bash
echo "monitor-environment" >> "\${RUN_BASE_PATH}/work/k-commands.log"
exit ${exit_code}
MOCK
  chmod +x "${TEST_MOCK_BIN}/monitor-environment"
}

# A clean up step (clean-up-preparation, clean-up-namespaced) that does nothing
# and succeeds, or exits with the code given. It writes its name to the k log,
# so a test can tell what it came after.
install_mock_clean_up_step() {
  local step="$1"
  local exit_code="${2:-0}"
  cat > "${TEST_MOCK_BIN}/${step}" << MOCK
#!/usr/bin/env bash
echo "${step}" >> "\${RUN_BASE_PATH}/work/k-commands.log"
exit ${exit_code}
MOCK
  chmod +x "${TEST_MOCK_BIN}/${step}"
}

# Every clean up step deploy calls, each doing nothing and succeeding
install_mock_clean_up() {
  install_mock_clean_up_step clean-up-preparation
  install_mock_clean_up_step clean-up-namespaced
}

# A deploy state as its ConfigMap reads, as JSON on stdout. Its resourceVersion
# is always 7.
#
#   deploy_state_document <environment> <state> <version> [holder] [finished version] [finished at]
#
# The version is the one being or last deployed. A state of deploying wants a
# holder. The last version to finish is the version itself unless said, and
# "none" for an environment where nothing has finished yet.
deploy_state_document() {
  local environment="$1"
  local state="$2"
  local version="$3"
  local holder="${4:-}"
  local finished_version="${5:-${version}}"
  local finished_at="${6:-2026-11-29T10:16:20Z}"
  local finished=""
  if [[ "${finished_version}" != "none" ]]; then
    finished="\"finished-at\":\"${finished_at}\",\"finished-version\":\"${finished_version}\","
  fi
  local held=""
  if [[ -n "${holder}" ]]; then
    held="\"holder\":\"${holder}\","
  fi
  printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"%s-deploy-state","resourceVersion":"7"},"data":{%s%s"phase":"Main deploy","state":"%s","version":"%s"}}\n' \
    "${environment}" "${finished}" "${held}" "${state}" "${version}"
}

# Put a deploy state in the fake cluster for an environment. Arguments as
# deploy_state_document.
deploy_state_holds() {
  local documents="${RUN_BASE_PATH}/work/mock-k-cluster/configmap-documents"
  mkdir -p "${documents}"
  deploy_state_document "$@" > "${documents}/$1-deploy-state"
}

# Have the deploy state in the fake cluster change once it has been read a
# number of times as it is: what another deploy ending looks like to one that
# is waiting for it.
#
#   deploy_state_then <reads before it changes> <environment> <state> <version> [...]
deploy_state_then() {
  local reads="$1"
  shift
  local documents="${RUN_BASE_PATH}/work/mock-k-cluster/configmap-documents"
  mkdir -p "${documents}"
  deploy_state_document "$@" > "${documents}/$1-deploy-state.then"
  echo "${reads}" > "${documents}/$1-deploy-state.reads-left"
}

# Have the next claims of the deploy state refused, as a write that lost to
# another is: so many of them, then they go through
deploy_state_claim_is_refused() {
  mkdir -p "${RUN_BASE_PATH}/work/mock-k-cluster"
  echo "$1" > "${RUN_BASE_PATH}/work/mock-k-cluster/patch-conflicts"
}

# A claim-deploy that claims at once and writes down that it did, as a line
# "claimed|<phase>" in work/deploy-state-calls.log beside what
# record-deploy-state was called with. Given a time, it says this version has
# already finished then, and claims nothing.
install_mock_claim_deploy() {
  local finished_at="${1:-}"
  cat > "${TEST_MOCK_BIN}/claim-deploy" << MOCK
#!/usr/bin/env bash
if [[ -n "${finished_at}" ]]; then
  mkdir -p "\${RUN_BASE_PATH}/work/deploy-state"
  echo "${finished_at}" > "\${RUN_BASE_PATH}/work/deploy-state/already-finished"
  exit 0
fi
echo "claimed|\$1" >> "\${RUN_BASE_PATH}/work/deploy-state-calls.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/claim-deploy"
}

# A record-deploy-state that writes down how it was called, one call to a line
# in work/deploy-state-calls.log with a | between its arguments, and touches
# nothing else
install_mock_record_deploy_state() {
  cat > "${TEST_MOCK_BIN}/record-deploy-state" << 'MOCK'
#!/usr/bin/env bash
(IFS='|'; echo "$*") >> "${RUN_BASE_PATH}/work/deploy-state-calls.log"
MOCK
  chmod +x "${TEST_MOCK_BIN}/record-deploy-state"
}

install_mock_notify_images_changed() {
  cat > "${TEST_MOCK_BIN}/notify-images-changed" << 'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
  chmod +x "${TEST_MOCK_BIN}/notify-images-changed"
}

# The cleanup policy ConfigMap as the env or RP build writes it into the image:
# the policy document under one key, the schema it was validated against under
# the other. Both default to the fixtures - a real KaptainPM schema and a
# document that validates against it - and either can be overridden to exercise
# a failure.
write_cleanup_policy_configmap() {
  local document="${1-$(cat "${FIXTURES_DIR}/cleanup/cleanup-policy.yaml")}"
  local schema="${2-$(cat "${FIXTURES_DIR}/cleanup/kaptainpm-schema.json")}"
  local manifest="${RUN_BASE_PATH}/manifests/kaptain-environment-cleanup-policy.yaml"
  mkdir -p "${RUN_BASE_PATH}/manifests"
  {
    echo "apiVersion: v1"
    echo "kind: ConfigMap"
    echo "metadata:"
    echo "  name: run-test-env-cleanup-policy"
    echo "data:"
    echo "  cleanup-policy.yaml: |"
    sed "s/^/    /" <<< "${document}"
    echo "  kaptainpm-schema.json: |"
    sed "s/^/    /" <<< "${schema}"
  } > "${manifest}"
}

copy_fixture_manifests() {
  cp "${FIXTURES_DIR}/manifests/"* "${TEST_RUN_BASE}/manifests/"
}

copy_fixture_templates() {
  cp "${FIXTURES_DIR}/templates/"* "${TEST_RUN_BASE}/manifests/"
}

copy_fixture_secrets() {
  # Copy secrets to the secrets dir (excluding passphrase)
  for f in "${FIXTURES_DIR}/secrets/"*; do
    [[ -f "$f" ]] || continue
    fname=$(basename "$f")
    if [[ "${fname}" != "environmentPassphrase" ]]; then
      cp "$f" "${TEST_RUN_BASE}/secrets/"
    fi
  done
  # Copy passphrase to the mount secret dir
  cp "${FIXTURES_DIR}/secrets/environmentPassphrase" "${TEST_MOUNT_BASE}/secret/environmentPassphrase"
}
