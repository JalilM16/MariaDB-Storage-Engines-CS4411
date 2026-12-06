#!/bin/bash
# Supplementary checks for results_tx.txt (NOT part of the original task scripts).
#  S1 - T3 on MyRocks again, with rocksdb_lock_wait_timeout raised from its default of 1 s to 10 s
#       for session B, to show whether B waits for A's COMMIT (in the main run B timed out after ~1 s).
#  S2 - T4 on Aria again with client errors shown, to check that the low counter comes from lost
#       updates and not from client sessions aborting on an error.
source "$(dirname "$0")/common.sh"

hr "S1: T3 on MyRocks with session B's rocksdb_lock_wait_timeout = 10 s"
M tx -e "DROP TABLE IF EXISTS acct_rocksdb;
         CREATE TABLE acct_rocksdb (id INT PRIMARY KEY, bal INT NOT NULL) ENGINE=RocksDB;
         INSERT INTO acct_rocksdb VALUES (1,100),(2,100),(3,100);"
M tx -e "START TRANSACTION; UPDATE acct_rocksdb SET bal = bal + 1 WHERE id = 1; SELECT SLEEP(5) INTO @x; COMMIT;" &
sleep 1
START=$(date +%s.%N)
M tx -e "SET SESSION rocksdb_lock_wait_timeout = 10; UPDATE acct_rocksdb SET bal = bal + 10 WHERE id = 1;"
END=$(date +%s.%N)
wait
awk -v s="$START" -v e="$END" 'BEGIN{printf "B UPDATE took %.2f s\n", e-s}'
M tx -e "SELECT id, bal FROM acct_rocksdb WHERE id = 1;"

hr "S2: T4 on Aria again, client errors NOT suppressed"
T=acct_aria
M tx -e "DROP TABLE IF EXISTS c_$T; CREATE TABLE c_$T (id INT PRIMARY KEY, v INT) ENGINE=Aria; INSERT INTO c_$T VALUES (1,0);"
for s in 1 2 3 4; do
  (
    SQL=""
    for i in $(seq 1 200); do
      SQL="$SQL START TRANSACTION; SELECT v INTO @v FROM c_$T WHERE id=1 FOR UPDATE; UPDATE c_$T SET v=@v+1 WHERE id=1; COMMIT;"
    done
    # Count completed transactions in this session: a final SELECT only runs if no statement failed.
    "$MDB_BIN/mariadb.exe" "${CONN[@]}" -N tx -e "$SQL SELECT 'session $s finished all 200 transactions';" 2>&1 | tr -d '\r'
  ) &
done
wait
echo "--- Aria: expected 800, got $(MR tx -e "SELECT v FROM c_$T WHERE id=1")"

hr "Supplement finished"
