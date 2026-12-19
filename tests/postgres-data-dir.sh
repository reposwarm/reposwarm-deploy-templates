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

# The start guard. An install made before postgres.dataDir has its database in
# the mount point. Started on another folder, Postgres would make a new, empty
# database beside it and report no error. An init container must stop the pod.
guard=helm/reposwarm/files/postgres-data-dir-guard.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# guard_exit <mount point> <data dir>: run the guard, print its exit code.
# What the guard says goes to $work/said.
guard_exit() {
  local code=0
  sh "$guard" "$1" "$2" >"$work/said" 2>&1 || code=$?
  echo "$code"
}

# An old database in the mount point, and the data dir set to another folder.
mkdir "$work/old"
echo 16 >"$work/old/PG_VERSION"
before=$(ls -lA "$work/old")
if [[ "$(guard_exit "$work/old" "$work/old/pgdata")" -ne 1 ]]; then
  echo "FAIL: the guard does not stop (exit 1) a start on a new folder beside an old database"
  failed=1
fi
for word in postgres.dataDir "$work/old"; do
  if ! grep -qF -- "$word" "$work/said"; then
    echo "FAIL: the guard's message does not name '$word'"
    failed=1
  fi
done
if [[ "$(ls -lA "$work/old")" != "$before" ]]; then
  echo "FAIL: the guard changed the volume"
  failed=1
fi

# The same volume with the data dir set to the mount point: the old install.
if [[ "$(guard_exit "$work/old" "$work/old")" -ne 0 ]]; then
  echo "FAIL: the guard stops an install that is set to the old path"
  failed=1
fi

# A new ext4 volume (only lost+found), and the same volume at its second start.
mkdir -p "$work/new/lost+found"
if [[ "$(guard_exit "$work/new" "$work/new/pgdata")" -ne 0 ]]; then
  echo "FAIL: the guard stops a new volume that holds only lost+found"
  failed=1
fi
mkdir "$work/new/pgdata"
echo 16 >"$work/new/pgdata/PG_VERSION"
if [[ "$(guard_exit "$work/new" "$work/new/pgdata")" -ne 0 ]]; then
  echo "FAIL: the guard stops the second start of a volume with its data below the mount point"
  failed=1
fi

# The StatefulSet must run that guard before Postgres: the same image, the
# same volume, and the mount point and the data dir as its two arguments.
rendered=$(helm template reposwarm helm/reposwarm --show-only templates/postgres-statefulset.yaml)
init=$(sed -n '/^      initContainers:$/,/^      containers:$/p' <<<"$rendered")
if ! grep -qF 'image: "postgres:16-alpine"' <<<"$init"; then
  echo "FAIL: no init container with the Postgres image in the StatefulSet"
  failed=1
fi
if ! grep -qF 'PG_VERSION' <<<"$init"; then
  echo "FAIL: the init container does not run the guard script"
  failed=1
fi
if ! grep -q "mountPath: $mount\$" <<<"$init"; then
  echo "FAIL: the init container does not mount the Postgres volume at $mount"
  failed=1
fi
args=$(sed -n '/^ *- data-dir-guard$/{n;N;s/ *- "\(.*\)"\n *- "\(.*\)"$/\1 \2/p;}' <<<"$init")
if [[ "$args" != "$mount $mount/pgdata" ]]; then
  echo "FAIL: the guard gets '${args}', want the mount point and the data dir"
  failed=1
fi

if [[ "$failed" -ne 0 ]]; then exit 1; fi
echo "ok: the in-cluster Postgres keeps its data in a folder below the mount point"
