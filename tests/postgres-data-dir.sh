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
  sed -n '/^      containers:$/,$p' | grep -q "mountPath: $mount\$"; then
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
for word in "postgres.dataDir=$work/old " "$work/old/pgdata"; do
  if ! grep -qF -- "$word" "$work/said"; then
    echo "FAIL: the guard's message does not name '$word'"
    failed=1
  fi
done
if [[ "$(ls -lA "$work/old")" != "$before" ]]; then
  echo "FAIL: the guard changed the volume"
  failed=1
fi

# An old database is still one when PG_VERSION is damaged or gone: without the
# guard, Postgres would start an empty database beside the other files.
mkdir -p "$work/empty" "$work/dir/PG_VERSION" "$work/link" "$work/base-only/base" "$work/global-only/global"
: >"$work/empty/PG_VERSION"
ln -s nowhere "$work/link/PG_VERSION"
for kind in empty dir link base-only global-only; do
  if [[ "$(guard_exit "$work/$kind" "$work/$kind/pgdata")" -ne 1 ]]; then
    echo "FAIL: the guard does not stop beside an old database whose PG_VERSION is: $kind"
    failed=1
  fi
done

# A database in the mount point and one in the data dir too: stop, and do not
# call the second one empty.
mkdir -p "$work/both/pgdata"
echo 16 >"$work/both/PG_VERSION"
echo 16 >"$work/both/pgdata/PG_VERSION"
if [[ "$(guard_exit "$work/both" "$work/both/pgdata")" -ne 1 ]]; then
  echo "FAIL: the guard does not stop when the mount point and the data dir both hold a database"
  failed=1
fi
if grep -q empty "$work/said"; then
  echo "FAIL: the guard calls a data dir that holds a database empty"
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
# same volume, read-only, and the mount point and the data dir as arguments.
# init_block <helm args...>: the init containers of the rendered StatefulSet.
init_block() {
  helm template reposwarm helm/reposwarm \
    --show-only templates/postgres-statefulset.yaml "$@" |
    sed -n '/^      initContainers:$/,/^      containers:$/p'
}
# guard_args <helm args...>: the two arguments the rendered guard gets.
guard_args() {
  init_block "$@" |
    sed -n '/^ *- data-dir-guard$/{n;N;s/ *- "\(.*\)"\n *- "\(.*\)"$/\1 \2/p;}'
}

init=$(init_block)
if [[ "$(sed -n '/^          command:$/{n;N;N;s/\n */ /g;s/^ *//;p;}' <<<"$init")" != "- sh - -c - |" ]]; then
  echo "FAIL: the init container does not start the guard with sh -c"
  failed=1
fi
# What it runs must be the guard script that was tested above, and nothing else.
script=$(sed -n '/^            - |$/,/^            - data-dir-guard$/p' <<<"$init" |
  sed '1d;$d;s/^ \{14\}//;s/^ *$//')
if [[ "$script" != "$(cat "$guard" 2>/dev/null)" ]]; then
  echo "FAIL: the init container does not run $guard as it is"
  failed=1
fi
if ! grep -q "^              mountPath: $mount\$" <<<"$init" ||
  ! grep -q '^            - name: postgres-data$' <<<"$init"; then
  echo "FAIL: the init container does not mount the Postgres volume at $mount"
  failed=1
fi
if ! grep -q '^              readOnly: true$' <<<"$init"; then
  echo "FAIL: the init container can write to the Postgres volume"
  failed=1
fi
if grep -q subPath <<<"$init"; then
  echo "FAIL: the init container sees only a part of the Postgres volume"
  failed=1
fi
if ! init_block --set postgres.image.tag=other | grep -qF 'image: "postgres:other"'; then
  echo "FAIL: the init container does not use the image of the Postgres container"
  failed=1
fi
args=$(guard_args)
if [[ "$args" != "$mount $mount/pgdata" ]]; then
  echo "FAIL: the guard gets '${args}', want the mount point and the data dir"
  failed=1
fi
# Another spelling of the mount point must not look like another folder.
args=$(guard_args --set postgres.dataDir=$mount/)
if [[ "$args" != "$mount $mount" ]]; then
  echo "FAIL: with postgres.dataDir=$mount/ the guard gets '${args}', want the mount point twice"
  failed=1
fi

# The guard reads PG_VERSION, base and global in the mount point as an old
# database. A data dir with such a first folder would start once and then be
# stopped at every later start, so the chart must refuse it.
for reserved in "$mount/base" "$mount/global/x" "$mount/PG_VERSION"; do
  if helm template reposwarm helm/reposwarm --set-string "postgres.dataDir=$reserved" >/dev/null 2>&1; then
    echo "FAIL: the chart renders with postgres.dataDir='$reserved', which the guard would take for an old database"
    failed=1
  fi
done

if [[ "$failed" -ne 0 ]]; then exit 1; fi
echo "ok: the in-cluster Postgres keeps its data in a folder below the mount point"
