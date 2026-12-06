#!/bin/bash
# ColumnStore needs its own helper processes running BEFORE MariaDB starts.
# A normal Linux server starts them with systemd; Docker has no systemd, so this script does it.
set -u

mkdir -p /var/lib/columnstore/data1 /var/lib/columnstore/local \
         /var/log/mariadb/columnstore/install /tmp/columnstore_tmp_files
chown -R mysql:mysql /var/lib/columnstore /var/log/mariadb /tmp/columnstore_tmp_files /etc/columnstore
rm -f /tmp/columnstore_tmp_files/StopColumnstore

as_mysql() { su -s /bin/bash mysql -c "$*"; }
JEMALLOC=$(ldconfig -p | grep -m1 libjemalloc | awk '{print $NF}')

echo "[columnstore-start] loading saved block map (BRM)"
python3 /usr/bin/mcs-loadbrm.py

echo "[columnstore-start] starting ColumnStore processes"
as_mysql "/usr/bin/workernode DBRM_Worker1";                 sleep 2
as_mysql "/usr/bin/controllernode";                          sleep 2
as_mysql "LD_PRELOAD=$JEMALLOC /usr/bin/PrimProc";           sleep 2
as_mysql "LD_PRELOAD=$JEMALLOC /usr/bin/WriteEngineServer";  sleep 2
as_mysql "/usr/bin/DMLProc";                                 sleep 2
as_mysql "/usr/bin/DDLProc";                                 sleep 3

# First start only: create ColumnStore's internal system catalog
if [ ! -f /var/lib/columnstore/local/.syscat_done ]; then
  echo "[columnstore-start] creating system catalog (first start)"
  as_mysql "/usr/bin/dbbuilder 7" && touch /var/lib/columnstore/local/.syscat_done
fi

# On "docker compose stop": stop MariaDB, save the block map, then stop ColumnStore cleanly
stop_all() {
  echo "[columnstore-start] stopping"
  kill -TERM "$MARIADB_PID" 2>/dev/null; wait "$MARIADB_PID"
  pkill DDLProc; pkill DMLProc; pkill WriteEngineServer; pkill PrimProc; sleep 2
  as_mysql "python3 /usr/bin/mcs-savebrm.py"
  pkill controllernode; pkill workernode; sleep 1
  exit 0
}
trap stop_all TERM INT

# Hand over to the normal MariaDB startup
docker-entrypoint.sh "$@" &
MARIADB_PID=$!
wait "$MARIADB_PID"
