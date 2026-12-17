#!/usr/bin/env bash
# The browser calls /v1 with no API token (reposwarm-ui/src/lib/api.ts), and
# the API wants one on /v1. Only the UI's own /v1 proxy adds it. So nothing in
# front of the UI may send /v1 straight to the API.
set -euo pipefail
cd "$(dirname "$0")/.."

nginx=terraform/docker-compose-prod/nginx.conf
if grep -nE 'location +/v1' "$nginx"; then
  echo "FAIL: $nginx sends /v1 to the API, past the UI proxy"
  exit 1
fi

# The chart's Ingress, turned on with its default hosts.
ingress=$(helm template reposwarm helm/reposwarm \
  --set ingress.enabled=true --show-only templates/ingress.yaml)
if grep -n 'name: reposwarm-api' <<<"$ingress"; then
  echo "FAIL: the chart's default Ingress routes a path to the API service"
  exit 1
fi
if ! grep -q 'name: reposwarm-ui' <<<"$ingress"; then
  echo "FAIL: the chart's default Ingress has no route to the UI service"
  exit 1
fi
echo "ok: /v1 reaches the UI proxy on the VM and in the chart's Ingress"
