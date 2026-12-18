#!/usr/bin/env bash
# worker.useBedrock arrives as a string from values.yaml ("false") and as a
# boolean from `helm --set worker.useBedrock=true`, from a values file with
# `useBedrock: true`, and from the EKS template (terraform/aws-eks/helm.tf).
# The chart must render for both types, and set CLAUDE_CODE_USE_BEDROCK on the
# worker only when the value is true.
set -euo pipefail
cd "$(dirname "$0")/.."

values_dir=$(mktemp -d)
trap 'rm -rf "$values_dir"' EXIT
printf 'worker:\n  useBedrock: true\n' >"$values_dir/bool-true.yaml"
printf 'worker:\n  useBedrock: false\n' >"$values_dir/bool-false.yaml"

failed=0

# check <on|off> <helm args...>: render the worker and look for the variable.
check() {
  local want=$1 worker
  shift
  if ! worker=$(helm template reposwarm helm/reposwarm \
    --show-only templates/worker-deployment.yaml "$@" 2>&1); then
    echo "FAIL: the chart does not render with: ${*:-chart defaults}"
    echo "$worker"
    failed=1
    return
  fi
  local got=off
  # The chart sets the variable to "1"; any other value is not "on".
  if grep -A1 'name: CLAUDE_CODE_USE_BEDROCK$' <<<"$worker" | grep -q 'value: "1"$'; then
    got=on
  fi
  if [[ "$got" != "$want" ]]; then
    echo "FAIL: CLAUDE_CODE_USE_BEDROCK is $got, want $want, with: ${*:-chart defaults}"
    failed=1
  fi
}

check off
check on --set worker.useBedrock=true
check off --set worker.useBedrock=false
check on --set-string worker.useBedrock=true
check off --set-string worker.useBedrock=false
check on -f "$values_dir/bool-true.yaml"
check off -f "$values_dir/bool-false.yaml"
# Anything that is not true stays off: no value, and strings that only look like yes.
check off --set worker.useBedrock=null
check off --set-string worker.useBedrock=yes
check off --set-string worker.useBedrock=True

if [[ "$failed" -ne 0 ]]; then exit 1; fi
echo "ok: worker.useBedrock works as a string and as a boolean"
