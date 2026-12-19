#!/bin/sh
# Start guard for the in-cluster Postgres. Arguments: <mount point> <data dir>.
#
# Before postgres.dataDir existed, the database lived in the mount point of the
# volume. If one is still there and the data dir is another folder, Postgres
# would make a new, empty database beside it and report no error. This stops
# the pod first and says what to set. It only reads; it changes nothing.
mount=$1
data_dir=$2

if [ "$data_dir" != "$mount" ] && [ -e "$mount/PG_VERSION" ]; then
  cat >&2 <<MESSAGE
STOP: postgres.dataDir is $data_dir, but this volume already holds a
database in $mount (PG_VERSION is there). Postgres would start a new, empty
database beside it.

To keep that database, set postgres.dataDir=$mount and upgrade again,
then delete this pod so that it starts with the new setting.
Chart README: "Upgrading an in-cluster Postgres". Nothing was changed.
MESSAGE
  exit 1
fi
