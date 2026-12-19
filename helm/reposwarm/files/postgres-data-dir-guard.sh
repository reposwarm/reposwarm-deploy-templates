#!/bin/sh
# Start guard for the in-cluster Postgres. Arguments: <mount point> <data dir>.
#
# Before postgres.dataDir existed, the database lived in the mount point of the
# volume. If one is still there and the data dir is another folder, Postgres
# would start beside it, on a new and empty database, and report no error. This
# stops the pod first and says what to set. It only reads; it changes nothing.
mount=$1
data_dir=$2

# holds_database <folder>: PG_VERSION marks a database. base and global are
# checked too, so that a database with a lost PG_VERSION still counts.
holds_database() {
  [ -e "$1/PG_VERSION" ] || [ -L "$1/PG_VERSION" ] || [ -d "$1/base" ] || [ -d "$1/global" ]
}

if [ "$data_dir" != "$mount" ] && holds_database "$mount"; then
  if holds_database "$data_dir"; then
    there="which holds another database"
  else
    there="on a new, empty database"
  fi
  cat >&2 <<MESSAGE
STOP: postgres.dataDir is $data_dir, but this volume already holds a
database in $mount, the place this chart used before postgres.dataDir existed.
Postgres would not use it: it would start in $data_dir,
$there.

To keep the database in $mount, set postgres.dataDir=$mount and upgrade
again, then delete this pod so that it starts with the new setting.
To use $data_dir, move the database files out of $mount first.
Chart README: "Upgrading an in-cluster Postgres". Nothing was changed.
MESSAGE
  exit 1
fi
