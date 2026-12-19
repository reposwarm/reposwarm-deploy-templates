#!/usr/bin/env bash
# RDS Postgres 15 and later refuses a connection without TLS (rds.force_ssl is
# 1 by default), and Temporal uses TLS to Postgres only when told to:
# POSTGRES_TLS_ENABLED for the schema setup (auto-setup.sh) and SQL_TLS_ENABLED
# for the server (config_template.yaml). The chart value temporal.postgres.tls
# must set them, the in-cluster Postgres (no TLS) must stay without them, and
# the EKS template, which builds such an RDS, must turn the value on.
set -euo pipefail
cd "$(dirname "$0")/.."

tls_vars="POSTGRES_TLS_ENABLED POSTGRES_TLS_DISABLE_HOST_VERIFICATION SQL_TLS_ENABLED"

values_dir=$(mktemp -d)
trap 'rm -rf "$values_dir"' EXIT
printf 'temporal:\n  postgres:\n    tls: true\n' >"$values_dir/bool-true.yaml"
printf 'temporal:\n  postgres:\n    tls: false\n' >"$values_dir/bool-false.yaml"

failed=0

# check <on|off> <helm args...>: render Temporal and look for the three variables.
check() {
  local want=$1 temporal var got
  shift
  if ! temporal=$(helm template reposwarm helm/reposwarm \
    --show-only templates/temporal-deployment.yaml "$@" 2>&1); then
    echo "FAIL: the chart does not render with: ${*:-chart defaults}"
    echo "$temporal"
    failed=1
    return
  fi
  for var in $tls_vars; do
    got=off
    # Anchored at the list dash, so a commented-out line does not count.
    if grep -A1 "^ *- name: $var\$" <<<"$temporal" | grep -q '^ *value: "true"$'; then
      got=on
    elif grep -q "^ *- name: $var\$" <<<"$temporal"; then
      got="set, but not to \"true\""
    fi
    if [[ "$got" != "$want" ]]; then
      echo "FAIL: $var is $got, want $want, with: ${*:-chart defaults}"
      failed=1
    fi
  done
}

check off
check on --set temporal.postgres.tls=true
check off --set temporal.postgres.tls=false
check on --set-string temporal.postgres.tls=true
check off --set-string temporal.postgres.tls=false
check on -f "$values_dir/bool-true.yaml"
check off -f "$values_dir/bool-false.yaml"
# No value is off: `helm upgrade --reuse-values` gives an older install none.
check off --set temporal.postgres.tls=null
check off --set-string temporal.postgres.tls=

# Any other value must stop the render. Left as "off", someone who wrote "yes"
# would believe the link is encrypted when it is not.
for odd in yes True 1; do
  if helm template reposwarm helm/reposwarm \
    --set-string "temporal.postgres.tls=$odd" >/dev/null 2>&1; then
    echo "FAIL: the chart renders with temporal.postgres.tls='$odd', which is neither true nor false"
    failed=1
  fi
done
if helm template reposwarm helm/reposwarm \
  --set temporal.postgres.tls.enabled=true >/dev/null 2>&1; then
  echo "FAIL: the chart renders with temporal.postgres.tls as a map"
  failed=1
fi

# The EKS template's shape: external RDS, TLS on.
check on --set postgres.enabled=false \
  --set temporal.postgres.host=db.example.us-east-1.rds.amazonaws.com \
  --set temporal.postgres.tls=true

# The EKS template builds an RDS that wants TLS, so it must set the value.
eks=terraform/aws-eks/helm.tf
if ! grep -EA1 '^ +name += "temporal.postgres.tls"$' "$eks" | grep -Eq '^ +value += "true"$'; then
  echo "FAIL: $eks does not set temporal.postgres.tls to \"true\""
  failed=1
fi

if [[ "$failed" -ne 0 ]]; then exit 1; fi
echo "ok: temporal.postgres.tls sets Temporal's Postgres TLS variables, and EKS turns it on"
