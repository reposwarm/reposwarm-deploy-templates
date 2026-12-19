#!/usr/bin/env bash
# A new ext4 volume holds a lost+found folder at its root, and initdb refuses a
# data directory that is not empty. So the in-cluster Postgres must keep its
# data in a folder below the mount point, not in the mount point itself.
# postgres.dataDir names that folder. An install made before this value existed
# has its data in the mount point and must be able to keep it there.
set -euo pipefail
cd "$(dirname "$0")/.."

mount=/var/lib/postgresql/data
failed=0

# pgdata <helm args...>: print the PGDATA value of the rendered StatefulSet,
# or nothing when it has none.
pgdata() {
  helm template reposwarm helm/reposwarm \
    --show-only templates/postgres-statefulset.yaml "$@" |
    sed -n '/name: PGDATA$/{n;s/^ *value: "\(.*\)"$/\1/p;}'
}

# The volume must still be mounted where the test thinks it is.
if ! helm template reposwarm helm/reposwarm --show-only templates/postgres-statefulset.yaml |
  grep -q "mountPath: $mount\$"; then
  echo "FAIL: the Postgres volume is not mounted at $mount"
  failed=1
fi

got=$(pgdata)
if [[ "$got" != "$mount"/?* ]]; then
  echo "FAIL: with chart defaults PGDATA is '${got}', want a folder below $mount"
  failed=1
fi

# An install from before this value keeps its data in the mount point.
got=$(pgdata --set postgres.dataDir=$mount)
if [[ "$got" != "$mount" ]]; then
  echo "FAIL: with postgres.dataDir=$mount PGDATA is '${got}', want $mount"
  failed=1
fi

# Another spelling of the mount point is the mount point.
got=$(pgdata --set postgres.dataDir=$mount/)
if [[ "$got" != "$mount" ]]; then
  echo "FAIL: with postgres.dataDir=$mount/ PGDATA is '${got}', want $mount"
  failed=1
fi

# A path that is not on the volume would lose the data at the next pod restart.
# ".." can leave the volume from a path that starts inside it.
for bad in /tmp/pgdata /var/lib/postgresql /var/lib/postgresql/database "" \
  "$mount/../x" "$mount/pgdata/../../x"; do
  if helm template reposwarm helm/reposwarm --set-string "postgres.dataDir=$bad" >/dev/null 2>&1; then
    echo "FAIL: the chart renders with postgres.dataDir='$bad', which is not on the volume"
    failed=1
  fi
done

# `helm upgrade --reuse-values` gives an old install no value at all. That must
# stop the render too, not pick a path for a database that may exist elsewhere.
if helm template reposwarm helm/reposwarm --set postgres.dataDir=null >/dev/null 2>&1; then
  echo "FAIL: the chart renders with no postgres.dataDir at all"
  failed=1
fi

if [[ "$failed" -ne 0 ]]; then exit 1; fi
echo "ok: the in-cluster Postgres keeps its data in a folder below the mount point"
