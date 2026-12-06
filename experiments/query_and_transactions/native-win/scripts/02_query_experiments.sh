#!/bin/bash
# Task 3: query processing experiments.
#  Part A - what each engine tells the optimizer (SHOW TABLE STATUS / index cardinality)
#  Part B - same 4 queries on every engine: EXPLAIN FORMAT=JSON + ANALYZE FORMAT=JSON
#  Part C - histograms: plans/estimates BEFORE vs AFTER  ANALYZE TABLE ... PERSISTENT FOR ALL
source "$(dirname "$0")/common.sh"

Q1="SELECT COUNT(*), SUM(amount) FROM orders WHERE o_date BETWEEN '2024-03-01' AND '2024-03-31'"
Q2="SELECT * FROM orders WHERE o_id = 123456"
Q3="SELECT c.region, COUNT(*), SUM(o.amount) FROM customers c JOIN orders o ON o.c_id = c.c_id WHERE o.status = 'X' AND c.region = 'WEST' GROUP BY c.region"
Q4="SELECT c_id, COUNT(*) AS n FROM orders GROUP BY c_id ORDER BY n DESC LIMIT 5"
FILTER="SELECT COUNT(*) FROM orders WHERE status = 'X'"

# ---------------- Part A ----------------
hr "PART A: statistics each engine reports to the optimizer"
for E in $ENGINES; do
  DB=$(db_for "$E")
  echo "--- $E ($DB) ---"
  M "$DB" -e "SELECT TABLE_NAME, ENGINE, TABLE_ROWS AS est_rows, AVG_ROW_LENGTH, DATA_LENGTH, INDEX_LENGTH
              FROM information_schema.TABLES WHERE TABLE_SCHEMA='$DB';"
  M "$DB" -e "SELECT TABLE_NAME, INDEX_NAME, CARDINALITY FROM information_schema.STATISTICS
              WHERE TABLE_SCHEMA='$DB' ORDER BY TABLE_NAME, INDEX_NAME;"
done

# Remove any persistent stats so Part B/C start from engine-supplied stats only
for E in $ENGINES; do
  DB=$(db_for "$E")
  M -e "DELETE FROM mysql.table_stats  WHERE db_name='$DB';
        DELETE FROM mysql.column_stats WHERE db_name='$DB';
        DELETE FROM mysql.index_stats  WHERE db_name='$DB';
        FLUSH TABLES;"
done

# ---------------- Part B ----------------
hr "PART B: same queries on every engine (no histograms yet)"
for E in $ENGINES; do
  DB=$(db_for "$E")
  for QN in Q1 Q2 Q3 Q4; do
    Q="${!QN}"
    echo; echo "##### $E  $QN : $Q"
    echo "--- EXPLAIN (tabular)"
    M "$DB" -e "EXPLAIN $Q;"
    echo "--- EXPLAIN FORMAT=JSON"
    MR "$DB" -e "EXPLAIN FORMAT=JSON $Q;"
    echo "--- ANALYZE FORMAT=JSON (actual rows r_rows and time r_total_time_ms)"
    MR "$DB" -e "ANALYZE FORMAT=JSON $Q;"
  done
done

# ---------------- Part C ----------------
hr "PART C: histograms -- BEFORE persistent statistics"
for E in $ENGINES; do
  DB=$(db_for "$E")
  echo; echo "##### $E BEFORE: filter on non-indexed skewed column (true selectivity 0.5%)"
  M "$DB" -e "EXPLAIN EXTENDED $FILTER;"
  echo "##### $E BEFORE: Q3 join"
  M "$DB" -e "EXPLAIN EXTENDED $Q3;"
  MR "$DB" -e "ANALYZE FORMAT=JSON $Q3;"
done

hr "Collecting engine-independent statistics + histograms"
for E in $ENGINES; do
  DB=$(db_for "$E")
  M "$DB" -e "ANALYZE TABLE customers PERSISTENT FOR ALL;
              ANALYZE TABLE orders    PERSISTENT FOR ALL;"
  echo "--- histograms stored for $DB"
  M -e "SELECT table_name, column_name, hist_type,
               LEFT(CAST(histogram AS CHAR), 300) AS histogram_start
        FROM mysql.column_stats
        WHERE db_name='$DB' AND column_name IN ('status','region');"
done

hr "PART C: histograms -- AFTER persistent statistics"
for E in $ENGINES; do
  DB=$(db_for "$E")
  echo; echo "##### $E AFTER: filter on non-indexed skewed column"
  M "$DB" -e "EXPLAIN EXTENDED $FILTER;"
  echo "##### $E AFTER: Q3 join"
  M "$DB" -e "EXPLAIN EXTENDED $Q3;"
  MR "$DB" -e "ANALYZE FORMAT=JSON $Q3;"
done

hr "Task 3 finished"
