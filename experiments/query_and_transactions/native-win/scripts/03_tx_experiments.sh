#!/bin/bash
# Task 4: transaction experiments, InnoDB vs Aria (and MyRocks if loaded).
#  T1 - ROLLBACK
#  T2 - isolation levels (non-repeatable read / dirty read)
#  T3 - concurrent writes: does a second writer wait for the first transaction?
#  T4 - lost updates under concurrent read-modify-write transactions
# (The crash test is separate: crash_test.ps1, run from Windows.)
source "$(dirname "$0")/common.sh"
M -e "CREATE DATABASE IF NOT EXISTS tx;"

reset_tables() {
  for E in $ENGINES; do
    T="acct_$(echo "$E" | tr 'A-Z' 'a-z')"
    M tx -e "DROP TABLE IF EXISTS $T;
             CREATE TABLE $T (id INT PRIMARY KEY, bal INT NOT NULL) ENGINE=$E;
             INSERT INTO $T VALUES (1,100),(2,100),(3,100);"
  done
}

# ---------------- T1 ----------------
hr "T1: ROLLBACK"
reset_tables
for E in $ENGINES; do
  T="acct_$(echo "$E" | tr 'A-Z' 'a-z')"
  echo "--- $E"
  M -vv tx -e "START TRANSACTION;
               UPDATE $T SET bal = bal - 50 WHERE id = 1;
               ROLLBACK;
               SHOW WARNINGS;
               SELECT id, bal FROM $T WHERE id = 1;"
done

# ---------------- T2 ----------------
hr "T2: isolation levels. Session A reads row 1 three times while session B updates it."
echo "Timeline: A read1 (t=0) | B UPDATE bal=999 (t=0.5) | A read2 (t=1.5, B NOT committed) | B COMMIT (t=2.5) | A read3 (t=3.5)"
for LEVEL in "READ UNCOMMITTED" "READ COMMITTED" "REPEATABLE READ"; do
  reset_tables
  for E in $ENGINES; do
    T="acct_$(echo "$E" | tr 'A-Z' 'a-z')"
    echo; echo "--- $E @ $LEVEL"
    M -N tx -e "SET SESSION TRANSACTION ISOLATION LEVEL $LEVEL;
                START TRANSACTION;
                SELECT CONCAT('A read1: ', bal) FROM $T WHERE id = 1;
                SELECT SLEEP(1.5) INTO @x;
                SELECT CONCAT('A read2: ', bal) FROM $T WHERE id = 1;
                SELECT SLEEP(2) INTO @x;
                SELECT CONCAT('A read3: ', bal) FROM $T WHERE id = 1;
                COMMIT;" > /tmp/a.txt &
    sleep 0.5
    M -N tx -e "START TRANSACTION;
                UPDATE $T SET bal = 999 WHERE id = 1;
                SELECT SLEEP(2) INTO @x;
                COMMIT;" &
    wait
    cat /tmp/a.txt
  done
done
echo
echo "Expected (transactional engine): RU 100/999/999 (dirty read), RC 100/100/999 (non-repeatable read), RR 100/100/100."
echo "Non-transactional engine (Aria): 100/999/999 at every level -- isolation levels have no effect."

# ---------------- T3 ----------------
hr "T3: concurrent writes. A updates row 1 and holds its transaction 5 s; B then updates row 1."
reset_tables
for E in $ENGINES; do
  T="acct_$(echo "$E" | tr 'A-Z' 'a-z')"
  echo "--- $E"
  M tx -e "START TRANSACTION; UPDATE $T SET bal = bal + 1 WHERE id = 1; SELECT SLEEP(5) INTO @x; COMMIT;" &
  sleep 1
  START=$(date +%s.%N)
  M tx -e "UPDATE $T SET bal = bal + 10 WHERE id = 1;"
  END=$(date +%s.%N)
  wait
  awk -v s="$START" -v e="$END" 'BEGIN{printf "B UPDATE took %.2f s\n", e-s}' 
  M tx -e "SELECT id, bal FROM $T WHERE id = 1;"
done
echo "Expected: InnoDB/MyRocks make B wait ~4 s (row lock held to commit). Aria: B waits only for A's single statement."

# ---------------- T4 ----------------
hr "T4: lost updates. 4 sessions x 200 transactions: read balance, then write balance+1."
for E in $ENGINES; do
  T="acct_$(echo "$E" | tr 'A-Z' 'a-z')"
  M tx -e "DROP TABLE IF EXISTS c_$T; CREATE TABLE c_$T (id INT PRIMARY KEY, v INT) ENGINE=$E; INSERT INTO c_$T VALUES (1,0);"
  for s in 1 2 3 4; do
    (
      SQL=""
      for i in $(seq 1 200); do
        SQL="$SQL START TRANSACTION; SELECT v INTO @v FROM c_$T WHERE id=1 FOR UPDATE; UPDATE c_$T SET v=@v+1 WHERE id=1; COMMIT;"
      done
      M tx -e "$SQL" 2>/dev/null
    ) &
  done
  wait
  echo "--- $E: expected 800, got $(MR tx -e "SELECT v FROM c_$T WHERE id=1")"
done
echo "SELECT ... FOR UPDATE locks the row until COMMIT on transactional engines, so no update is lost."
echo "On Aria the lock ends with each statement, so updates can be lost between the SELECT and the UPDATE."

hr "Task 4 (T1-T4) finished"
