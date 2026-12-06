#!/bin/bash
# Shared helpers, NATIVE WINDOWS version (run with Git Bash on the host).
# Same as ../../scripts/common.sh except that the client is the Windows mariadb.exe from the
# official 11.8 zip, connecting over TCP to port 3307 instead of running inside the container.

MDB_BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../mariadb-11.8.10-winx64/bin" && pwd)"
export MARIADB_ROOT_PASSWORD=fin
CONN=(--port=3307 --protocol=TCP -uroot -p"$MARIADB_ROOT_PASSWORD")

# mariadb.exe writes CRLF line endings; strip the CR so bash comparisons and tee'd output match Linux.
M()  { "$MDB_BIN/mariadb.exe" "${CONN[@]}" "$@" | tr -d '\r'; }          # normal client
MR() { "$MDB_BIN/mariadb.exe" "${CONN[@]}" -N -s -r "$@" | tr -d '\r'; } # raw output (for JSON plans)

hr() { echo; echo "=================================================================="; echo "$*"; echo "=================================================================="; }

# Engines available in this server (MyRocks is skipped if the plugin did not load)
ENGINES="InnoDB Aria"
if [ "$(MR -e "SELECT COUNT(*) FROM information_schema.ENGINES WHERE ENGINE='ROCKSDB' AND SUPPORT IN ('YES','DEFAULT')")" = "1" ]; then
  ENGINES="$ENGINES RocksDB"
fi

# database name for an engine: q_innodb, q_aria, q_rocksdb
db_for() { echo "q_$(echo "$1" | tr 'A-Z' 'a-z')"; }
