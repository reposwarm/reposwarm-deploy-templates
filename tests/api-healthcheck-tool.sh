#!/usr/bin/env bash
# The API image is node:24-alpine: it has BusyBox wget and no curl
# (reposwarm-api/Dockerfile). A healthcheck that calls curl can never pass,
# so the API container would show "unhealthy" for ever.
set -euo pipefail
cd "$(dirname "$0")/.."

compose=terraform/docker-compose-prod/docker-compose.yml

# The first "test:" line after "  api:" is the API service's healthcheck.
check=$(awk '/^  api:/ {in_api = 1} in_api && /test:/ {print; exit}' "$compose")

if [[ -z "$check" ]]; then
  echo "FAIL: found no healthcheck for the api service in $compose"
  exit 1
fi
if [[ "$check" == *curl* ]]; then
  echo "FAIL: the API healthcheck calls curl, which the API image does not have:"
  echo "$check"
  exit 1
fi
if [[ "$check" != *wget* ]]; then
  echo "FAIL: the API healthcheck does not call wget, the one HTTP tool in the API image:"
  echo "$check"
  exit 1
fi
echo "ok: the API healthcheck uses wget"
