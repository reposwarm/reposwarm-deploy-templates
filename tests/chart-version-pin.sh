#!/usr/bin/env bash
# The EKS template installs the chart from this repo and pins its version.
# The pin must be the chart's own version, or the two drift apart unseen.
set -euo pipefail
cd "$(dirname "$0")/.."

chart=$(sed -n 's/^version: *//p' helm/reposwarm/Chart.yaml)
pin=$(sed -n 's/^  version *= *"\(.*\)"$/\1/p' terraform/aws-eks/helm.tf)

if [[ -z "$chart" || "$pin" != "$chart" ]]; then
  echo "FAIL: terraform/aws-eks/helm.tf pins chart version '${pin}', helm/reposwarm/Chart.yaml says '${chart}'"
  exit 1
fi
echo "ok: the EKS template pins the chart's own version"
