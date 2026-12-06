# Query-processing and transaction experiments (Fin)

These are the experiments for **Section 5 (Query Processing Experiments)** and **Section 6 (Transaction
Experiments)** of the report. They compare InnoDB, Aria and MyRocks on one MariaDB 11.8 server with the
same data. ColumnStore is left out, because it pushes whole queries down to its own processes, so the
server's plan choices and transaction behaviour don't apply to it.

## What the experiments test

**Task 3: query processing** (`01_setup_data.sh`, `02_query_experiments.sh`)

The optimizer belongs to the server, but it plans with statistics supplied by each engine. The scripts load
the same deterministic dataset into one database per engine: `customers` has 20,000 rows with a skewed
`region` (2% `WEST`), and `orders` has 300,000 rows, indexes on `c_id` and `o_date`, and a skewed,
unindexed `status` (0.5% `'X'`). The data comes from the built-in Sequence engine, so no data files are needed.

- **Part A:** the row counts and index cardinalities each engine reports (`information_schema`).
- **Part B:** four queries on every engine, Q1 (date range), Q2 (primary-key lookup), Q3 (join with two
  skewed filters) and Q4 (grouped aggregate). Each is run with `EXPLAIN FORMAT=JSON` and
  `ANALYZE FORMAT=JSON` to compare estimated rows with actual rows (`r_rows`) and time.
- **Part C:** a filter on the unindexed `status` column and Q3, before and after
  `ANALYZE TABLE ... PERSISTENT FOR ALL` (engine-independent statistics with `JSON_HB` histograms).

**Task 4: transactions** (`03_tx_experiments.sh`, `crash_test.ps1`)

- **T1 Rollback:** `UPDATE`, then `ROLLBACK`.
- **T2 Isolation levels:** session A reads a row three times while session B updates it and commits,
  under `READ UNCOMMITTED`, `READ COMMITTED` and `REPEATABLE READ`.
- **T3 Concurrent writes:** does B's update of a row wait for A's open transaction?
- **T4 Lost updates:** 4 sessions x 200 read-modify-write transactions (`SELECT ... FOR UPDATE`, then
  `UPDATE`) on one counter (expected 800).
- **Crash test:** the server is killed (A) between the two statements of a money transfer, before
  `COMMIT`, and (B) halfway through one long `UPDATE`. Totals are checked after recovery. InnoDB and Aria only.

## Folder layout

| Path | What it is |
|---|---|
| `Dockerfile`, `docker-compose.yml`, `my.cnf` | Docker route: MariaDB 11.8 image plus `mariadb-plugin-rocksdb` |
| `scripts/` | The experiment scripts, run inside the container (`common.sh` holds shared helpers) |
| `crash_test.ps1` | Crash test for the Docker route (`docker kill`) |
| `native-win/` | The native-Windows route **we actually used**: adapted scripts, crash test and server start script |
| `results/` | Output of the runs used in the report |

## Two ways to run: Docker (planned) and native Windows (used)

The experiments were written for Docker, like the benchmarks in [`../../benchmarks/`](../../benchmarks/).
On the PC that ran them, Docker Desktop could not start its engine because hardware virtualization was
turned off in the BIOS. We therefore ran **MariaDB 11.8.10 from the official Windows zip, natively on
Windows 11**. The benchmarks used 11.8.9 in Docker.

The native route uses the same SQL and the same server settings (1 GB InnoDB buffer pool, 512 MB Aria page
cache, 512 MB RocksDB block cache, `JSON_HB` histograms). The Windows zip includes MyRocks (`ha_rocksdb.dll`),
so all three engines were tested. Plans, estimates and transaction behaviour depend on the server and the
engines, not on the OS. Times are single runs and should only be compared within these experiments, not with
the benchmark numbers.

### Route 1: Docker

From this folder, in PowerShell on the host. The container uses port 3307, like the benchmarks' InnoDB
container, so stop the benchmark containers first.

```powershell
docker compose up -d --build
docker exec mdb-fin mariadb -uroot -pfin -e "SHOW ENGINES"   # ROCKSDB should say YES; if not, the scripts skip MyRocks

# Task 3 (about 2 minutes)
docker exec mdb-fin bash /work/01_setup_data.sh        | Tee-Object results\results_setup.txt
docker exec mdb-fin bash /work/02_query_experiments.sh | Tee-Object results\results_query.txt

# Task 4 (about 3 minutes)
docker exec mdb-fin bash /work/03_tx_experiments.sh    | Tee-Object results\results_tx.txt
powershell -ExecutionPolicy Bypass -File .\crash_test.ps1 | Tee-Object results\results_crash.txt

docker compose down -v   # clean up
```

`scripts/` is mounted read-only at `/work` in the container. On Windows PowerShell 5.1, `Tee-Object` writes
UTF-16 files.

### Route 2: native Windows (used for the report)

See [`native-win/README.md`](native-win/README.md) for the one-time setup: download the zip, create the data
directory and write `my.ini`. Then, from this folder in **Git Bash**:

```bash
powershell -ExecutionPolicy Bypass -File native-win/start_server.ps1

bash native-win/scripts/01_setup_data.sh        | tee results/results_setup.txt
bash native-win/scripts/02_query_experiments.sh > results/results_query.txt
bash native-win/scripts/03_tx_experiments.sh    > results/results_tx.txt
bash native-win/scripts/04_tx_supplement.sh 2>&1 | tee results/results_tx_supplement.txt
powershell -ExecutionPolicy Bypass -File native-win/crash_test.ps1 2>&1 | tr -d '\r' | tee results/results_crash.txt
```

What differs from the Docker route:

- `native-win/scripts/common.sh` uses the Windows `mariadb.exe` over TCP (port 3307) and strips CRLF line
  endings. The SQL in `01`–`03` is identical to `scripts/`.
- `04_tx_supplement.sh` is an extra script. It re-runs T3 on MyRocks with a 10 s lock-wait timeout (the
  default is 1 s, so B timed out in the main run) and re-runs T4 on Aria with client errors shown, to rule
  out sessions stopping early.
- `native-win/crash_test.ps1` uses `taskkill /F /IM mariadbd.exe` instead of `docker kill`, and reads
  recovery messages from the server's error log. Test B sleeps 10 ms on every 50th row: Windows rounds the
  original `SLEEP(0.0002)` down to 0, so in the first run the statement finished before the crash
  (`native-win/results_crash_run1_testB_invalid.txt`, kept for the record). Before each crash it also prints
  how far the work had got.
- `native-win/rocksdb_stats_check.txt` is a check run after the experiments. MyRocks' statistics before and
  after a memtable flush explain why it reported 0 rows in Part A.

## Results and the report sections they feed

| File | Script | Report section |
|---|---|---|
| `results/results_setup.txt` | `01_setup_data.sh` | 5 Query Processing Experiments (dataset, row counts) |
| `results/results_query.txt` | `02_query_experiments.sh` | 5 Query Processing Experiments: Statistics Supplied by Each Engine (Part A), The Same Queries on Each Engine (Part B), Effect of Histograms (Part C) |
| `native-win/rocksdb_stats_check.txt` | manual check | 5 Query Processing Experiments (MyRocks statistics) |
| `results/results_tx.txt` | `03_tx_experiments.sh` | 6 Transaction Experiments: Rollback (T1), Isolation Levels (T2), Concurrent Writes (T3, T4) |
| `results/results_tx_supplement.txt` | `04_tx_supplement.sh` | 6 Transaction Experiments: Concurrent Writes |
| `results/results_crash.txt` | `native-win/crash_test.ps1` | 6 Transaction Experiments: Simulated Crash |

## Results at a glance

| | InnoDB | Aria | MyRocks |
|---|---|---|---|
| Q1 plan (date range) | full scan (range estimate 2x too high) | index range | index range |
| `ROLLBACK` | restored | not undone (warning 1196) | restored |
| Reads under RU / RC / RR | dirty / non-repeatable / snapshot | latest value at every level | RU rejected / non-repeatable / snapshot |
| Lost-update counter (expected 800) | 800 | 447 | 800 |
| Crash during 2-statement transfer | rolled back | debit kept (500,000 lost) | not tested |
| Crash during one long `UPDATE` | statement undone | statement undone | not tested |

## Login (local server only)

User `root`, password `fin`, port 3307.
