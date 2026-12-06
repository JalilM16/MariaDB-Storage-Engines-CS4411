#!/bin/bash
# Task 3 setup: load the SAME deterministic dataset into one database per engine.
#   customers: 20,000 rows, skewed region   (NORTH 70%, SOUTH 20%, EAST 8%, WEST 2%)
#   orders:   300,000 rows, skewed status   (F 97%, P 2.5%, X 0.5%), dates over 2024
# Uses MariaDB's built-in Sequence engine (seq_1_to_N), no external files needed.
source "$(dirname "$0")/common.sh"
hr "Engines found: $ENGINES"
M -e "SELECT VERSION();"

for E in $ENGINES; do
  DB=$(db_for "$E")
  hr "Loading $DB (ENGINE=$E)"
  M <<SQL
DROP DATABASE IF EXISTS $DB;
CREATE DATABASE $DB;
USE $DB;
CREATE TABLE customers (
  c_id     INT PRIMARY KEY,
  name     VARCHAR(30),
  region   VARCHAR(10),
  segment  VARCHAR(12)
) ENGINE=$E;
CREATE TABLE orders (
  o_id     INT PRIMARY KEY,
  c_id     INT NOT NULL,
  o_date   DATE NOT NULL,
  status   CHAR(1) NOT NULL,
  amount   DECIMAL(10,2) NOT NULL,
  note     VARCHAR(40),
  INDEX idx_c_id (c_id),
  INDEX idx_o_date (o_date)
) ENGINE=$E;

INSERT INTO customers
SELECT seq,
       CONCAT('cust_', seq),
       CASE WHEN (seq*7919) % 100 < 70 THEN 'NORTH'
            WHEN (seq*7919) % 100 < 90 THEN 'SOUTH'
            WHEN (seq*7919) % 100 < 98 THEN 'EAST'
            ELSE 'WEST' END,
       ELT(1 + seq % 4, 'RETAIL','WHOLESALE','ONLINE','GOV')
FROM seq_1_to_20000;

INSERT INTO orders
SELECT seq,
       1 + (seq*104729) % 20000,
       DATE('2024-01-01') + INTERVAL ((seq*31) % 366) DAY,
       CASE WHEN (seq*6151) % 1000 < 970 THEN 'F'
            WHEN (seq*6151) % 1000 < 995 THEN 'P'
            ELSE 'X' END,
       ROUND(5 + ((seq*2654435761) % 100000) / 100, 2),
       REPEAT('n', 20 + seq % 20)
FROM seq_1_to_300000;

SELECT '$E' AS engine,
       (SELECT COUNT(*) FROM customers) AS customers,
       (SELECT COUNT(*) FROM orders)    AS orders;
SQL
done
hr "Setup finished"
