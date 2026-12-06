#!/bin/bash
# Shared helpers. Runs INSIDE the container (docker exec mdb-fin bash /work/<script>.sh)

M()  { mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" "$@"; }          # normal client
MR() { mariadb -uroot -p"$MARIADB_ROOT_PASSWORD" -N -s -r "$@"; } # raw output (for JSON plans)

hr() { echo; echo "=================================================================="; echo "$*"; echo "=================================================================="; }

# Engines available in this server (MyRocks is skipped if the plugin did not load)
ENGINES="InnoDB Aria"
if [ "$(MR -e "SELECT COUNT(*) FROM information_schema.ENGINES WHERE ENGINE='ROCKSDB' AND SUPPORT IN ('YES','DEFAULT')")" = "1" ]; then
  ENGINES="$ENGINES RocksDB"
fi

# database name for an engine: q_innodb, q_aria, q_rocksdb
db_for() { echo "q_$(echo "$1" | tr 'A-Z' 'a-z')"; }
