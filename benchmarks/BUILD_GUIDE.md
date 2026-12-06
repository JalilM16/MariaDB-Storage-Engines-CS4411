# Benchmark Lab Build Guide

This guide describes the Docker lab used for the performance case study (Section 7 of the report) and how to
rerun every measurement. All the files it refers to are already in this folder.

MariaDB 11.8 LTS is used for every engine. The proposal named 12.3, but ColumnStore is not packaged for 12.3.

## Contents

1. Requirements
2. Lab layout
3. Engine containers
4. Tools container
5. sysbench OLTP (H1)
6. TPC-H (H3)
7. Disk size (H2)
8. Results and charts
9. Reference and troubleshooting

---

## 1. Requirements

- Docker Desktop with Docker Compose (tested on Windows 11 with the WSL 2 backend).
- About 5 GB of free disk space for the images, the TPC-H data and the database volumes.

All `docker compose` commands are run from this `benchmarks` folder, where `docker-compose.yml` is.
Commands below are labelled by where they run:

- **Host**: PowerShell (or any terminal) on the host machine.
- **Tools shell**: a bash shell inside the tools container, opened with `docker compose exec tools bash`.

To build all images (Host):
```powershell
docker compose build
```

---

## 2. Lab layout

| Service | Image | Host port | Main cache setting |
|---|---|---|---|
| `innodb` | `mariadb:11.8` | 3307 | `innodb_buffer_pool_size=2G` (`conf/innodb.cnf`) |
| `aria` | `mariadb:11.8` | 3308 | `aria_pagecache_buffer_size=2G` (`conf/aria.cnf`) |
| `myrocks` | `mariadb:11.8` + `mariadb-plugin-rocksdb` (`myrocks/Dockerfile`) | 3309 | `rocksdb_block_cache_size=2G` (`conf/myrocks.cnf`) |
| `columnstore` | `mariadb:11.8` + `mariadb-plugin-columnstore` (`columnstore/Dockerfile`) | 3310 | sized automatically from total RAM |
| `tools` | `ubuntu:24.04` with sysbench, dbgen/qgen, Python (`tools/Dockerfile`) | none | none |

- Inside Docker, the tools container reaches each engine by service name on port 3306 (`-h innodb`,
  `-h aria`, `-h myrocks`, `-h columnstore`). Ports 3307 to 3310 are only for connecting from the host.
- Login for every engine: user `root`, password `bench`.
- The tools container mounts this folder at `/bench`, so anything written to `/bench/results` appears in
  `results/` on the host. TPC-H data is kept in the `tpch-data` volume at `/data`.

**Fairness rule: only one engine container runs at a time** (plus `tools`), so the engines never compete for
CPU, memory or disk. To switch engines (Host):
```powershell
docker compose stop innodb
docker compose up -d myrocks
docker compose ps
```

---

## 3. Engine containers

### InnoDB and Aria
Both use the stock `mariadb:11.8` image with one configuration file each, giving every engine the same 2 GB
main cache. Quick check (Host):
```powershell
docker compose up -d innodb
docker compose exec innodb mariadb -uroot -pbench -e "SELECT VERSION(); SHOW ENGINES;"
docker compose stop innodb
```
Expected: `11.8.9-MariaDB` with InnoDB marked `DEFAULT`.

### MyRocks
`myrocks/Dockerfile` installs `mariadb-plugin-rocksdb`, which enables the engine by itself, so no
`plugin_load_add` line is needed.

### ColumnStore
Installing the ColumnStore plugin alone is not enough: the first start fails with `DBRM is read only`.
ColumnStore runs six processes of its own (`workernode`, `controllernode`, `PrimProc`, `WriteEngineServer`,
`DMLProc`, `DDLProc`) that must be running before the MariaDB server starts. A normal Linux install starts them
with systemd, which containers do not have, and MariaDB's official ColumnStore image is no longer maintained.

`columnstore/columnstore-start.sh` is used as the container entrypoint instead. It:
1. loads the saved block-resolution map (BRM) with `mcs-loadbrm.py`;
2. starts the six processes in order;
3. creates the system catalog on the first start only (`dbbuilder 7`);
4. hands over to the normal MariaDB entrypoint;
5. on `docker compose stop`, stops MariaDB, saves the BRM with `mcs-savebrm.py`, and stops the processes.

Related settings in `docker-compose.yml`:
- `shm_size: 512m`: the processes share memory, and Docker's 64 MB default is too small.
- `stop_grace_period: 60s`: gives the script time to save the BRM. The default 10 s can interrupt the save
  and corrupt the data.
- Two volumes: `/var/lib/mysql` for the server's files and `/var/lib/columnstore` for the column data.

The Dockerfile strips Windows line endings from the script (`sed 's/\r$//'`), so it still works if a checkout
converted them.

Start and test (Host). ColumnStore takes about 45 seconds to start:
```powershell
docker compose build columnstore
docker compose up -d columnstore
docker compose logs columnstore | Select-String "columnstore-start|ready for connections"
docker compose exec columnstore mariadb -uroot -pbench -e "CREATE DATABASE test_cs; CREATE TABLE test_cs.t (a INT) ENGINE=Columnstore; INSERT INTO test_cs.t VALUES (1),(2); SELECT SUM(a) FROM test_cs.t; DROP DATABASE test_cs;"
```
On the very first start, the log line `ERROR: ...BRM_saves_current does not exist` is expected, since no BRM
has been saved yet.

---

## 4. Tools container

`tools/Dockerfile` installs sysbench 1.0.20, the MariaDB client, Python 3 with pandas and matplotlib, and builds
`dbgen`/`qgen` from https://github.com/electrum/tpch-dbgen into `/opt/dbgen`. (`python3-dev` is needed for the
`mariadb` Python package to install.)

Check it (Host, then Tools shell):
```powershell
docker compose up -d innodb tools
docker compose exec tools bash
```
```bash
sysbench --version
mariadb -h innodb -uroot -pbench -e "SELECT VERSION();"
ls /opt/dbgen/dbgen /opt/dbgen/qgen
```

---

## 5. sysbench OLTP (tests H1)

Each engine gets 4 tables of 100,000 rows and three workloads, each run 3 times for 60 s with 8 threads:

| Test | Workload |
|---|---|
| `oltp_point_select` | primary-key lookups |
| `oltp_read_write` | mixed reads and updates in transactions |
| `oltp_write_only` | updates, deletes and inserts |

Start one engine (Host), then open the Tools shell. Set the target engine:

| Engine | `HOST` | `ENGINE` |
|---|---|---|
| InnoDB | `innodb` | `innodb` |
| Aria | `aria` | `aria` |
| MyRocks | `myrocks` | `rocksdb` |
| ColumnStore | `columnstore` | `columnstore` |

```bash
HOST=innodb
ENGINE=innodb
```
Shell variables are lost when the shell exits, so set them again in every new shell.

Run all tests (Tools shell):
```bash
if [ -z "$HOST" ] || [ -z "$ENGINE" ]; then echo "Set HOST and ENGINE first"; else
mkdir -p /bench/results/raw
mariadb -h $HOST -uroot -pbench -e "CREATE DATABASE IF NOT EXISTS sbtest;"
COMMON="--db-driver=mysql --mysql-host=$HOST --mysql-user=root --mysql-password=bench \
 --mysql-db=sbtest --mysql-storage-engine=$ENGINE --tables=4 --table-size=100000 \
 --mysql-ignore-errors=1213,1020,1205,1062"
for TEST in ${TESTS:-oltp_point_select oltp_read_write oltp_write_only}; do
  sysbench $TEST $COMMON prepare > /dev/null
  for RUN in 1 2 3; do
    echo "== $ENGINE  $TEST  run $RUN"
    sysbench $TEST $COMMON --threads=8 --time=60 --percentile=95 run \
      | tee /bench/results/raw/sysbench_${ENGINE}_${TEST}_run${RUN}.txt \
      | grep -E "transactions:|ignored errors|95th percentile"
  done
  sysbench $TEST $COMMON cleanup > /dev/null
done
echo "done: $ENGINE"
fi
```
About 10 minutes per engine. Set `TESTS="oltp_read_write oltp_write_only"` beforehand to run only some tests.

`--mysql-ignore-errors` counts these errors instead of aborting the run: 1213 (deadlock), 1205 (lock-wait
timeout), 1020 (record changed) and 1062 (duplicate key). Error 1062 occurs on Aria, which has no transactions:
another thread can insert between sysbench's delete and re-insert of the same key. The first Aria runs, made
without 1062 in the list, aborted on this error; their output is kept in `results/findings/`.

ColumnStore cannot run sysbench. The `prepare` step fails with `error 1069: Too many keys specified; max 0 keys
allowed`, because ColumnStore accepts no indexes, not even a primary key. The error is saved in
`results/findings/sysbench_columnstore_prepare_error.txt`.

---

## 6. TPC-H (tests H3)

TPC-H runs on InnoDB, MyRocks and ColumnStore, as planned in the proposal.

### 6a. Generate the data (once, Tools shell)
```bash
mkdir -p /data && cd /data
/opt/dbgen/dbgen -s 1 -b /opt/dbgen/dists.dss -f
cd /bench
```
Scale factor 1: 8 `.tbl` files, about 1 GB in total, 6,001,215 rows in `lineitem`.

### 6b. Schema, index and query files (already in `tpch/`)
- `schema_innodb.sql`, `schema_myrocks.sql`, `schema_columnstore.sql`: the standard `dss.ddl` in lowercase with
  `ENGINE=` added to each table. They were generated with:
  ```bash
  tr 'A-Z' 'a-z' < /opt/dbgen/dss.ddl | sed 's/;\s*$/ ENGINE=InnoDB;/' > schema_innodb.sql
  ```
  (and `ENGINE=ROCKSDB` / `ENGINE=Columnstore` for the other two). They contain no indexes.
- `indexes.sql`: 8 primary keys and 8 secondary indexes on join and date columns. They are built after loading
  so that index build time can be measured separately. Without them, InnoDB's multi-join queries do not finish
  in reasonable time (Q8 ran for over 9 minutes on a 10 MB test dataset).
- `make_queries.py`: runs `qgen -d` (default substitution parameters) for the 22 queries and converts two
  Oracle-specific constructs for MariaDB: `interval 'n' day (3)` becomes `interval 'n' day`, and
  `where rownum <= n` becomes `LIMIT n`. Output: `tpch/queries/q1.sql` to `q22.sql`. To regenerate:
  ```bash
  python /bench/tpch/make_queries.py
  ```

### 6c. Load, index and query one engine (Tools shell)

| Engine | `HOST` | `S` |
|---|---|---|
| InnoDB | `innodb` | `innodb` |
| MyRocks | `myrocks` | `myrocks` |
| ColumnStore | `columnstore` | `columnstore` |

```bash
HOST=innodb
S=innodb
```

**Load** (load time):
```bash
mkdir -p /bench/results/raw
EXTRA=""; [ "$S" = myrocks ] && EXTRA="SET SESSION rocksdb_commit_in_the_middle=1;"
mariadb -h $HOST -uroot -pbench -e "DROP DATABASE IF EXISTS tpch; CREATE DATABASE tpch;"
mariadb -h $HOST -uroot -pbench tpch < /bench/tpch/schema_$S.sql
for t in region nation supplier part partsupp customer orders lineitem; do
  s=$(date +%s%N)
  mariadb -h $HOST -uroot -pbench --local-infile=1 tpch -e \
    "$EXTRA LOAD DATA LOCAL INFILE '/data/$t.tbl' INTO TABLE $t FIELDS TERMINATED BY '|';"
  echo "$t $(( ($(date +%s%N)-s)/1000000 )) ms" | tee -a /bench/results/raw/load_$S.txt
done
mariadb -h $HOST -uroot -pbench tpch -e "SELECT COUNT(*) AS lineitem_rows FROM lineitem;"
```
`rocksdb_commit_in_the_middle` makes MyRocks commit during the bulk load instead of holding all 6 million rows
in one transaction.

**Build indexes** (index build time; skip for ColumnStore, which allows no indexes):
```bash
tr -d '\r' < /bench/tpch/indexes.sql | grep . | while read -r stmt; do
  s=$(date +%s%N)
  mariadb -h $HOST -uroot -pbench tpch -e "$EXTRA $stmt"
  echo "$(( ($(date +%s%N)-s)/1000000 )) ms  $stmt" | tee -a /bench/results/raw/index_$S.txt
done
mariadb -h $HOST -uroot -pbench tpch -e "ANALYZE TABLE region, nation, part, supplier, partsupp, customer, orders, lineitem;" > /dev/null
```

**Run the 22 queries, 3 times each** (query latency):
```bash
for RUN in 1 2 3; do
  for i in $(seq 1 22); do
    s=$(date +%s%N)
    if timeout 900 mariadb -h $HOST -uroot -pbench tpch < /bench/tpch/queries/q$i.sql > /dev/null 2>/tmp/err
      then r=OK; else r="FAIL $(head -c 150 /tmp/err)"; fi
    echo "run$RUN q$i $(( ($(date +%s%N)-s)/1000000 )) ms $r" | tee -a /bench/results/raw/tpch_$S.txt
  done
done
```
Each query has a 15-minute limit (`timeout 900`). A `FAIL` with no message means the limit was reached; a
`FAIL` with a message means the engine could not run the query. In our runs no query failed on any engine.

The load, index and query blocks append to their result files. Before rerunning an engine, move its old files
out of `results/raw/`.

---

## 7. Disk size (tests H2)

Measure right after Section 6c, while the engine holds the loaded and indexed data.

Size reported by MariaDB (Tools shell):
```bash
mariadb -h $HOST -uroot -pbench -e "
SELECT table_name, engine,
       ROUND(data_length/1024/1024,1)  AS data_mb,
       ROUND(index_length/1024/1024,1) AS index_mb,
       ROUND((data_length+index_length)/1024/1024,1) AS total_mb
FROM information_schema.TABLES WHERE table_schema='tpch' ORDER BY total_mb DESC;" \
| tee /bench/results/raw/size_$S.txt
```

Size on disk (Host), appended to the bottom of `results/raw/size_<engine>.txt`:
```powershell
docker compose exec innodb      du -sh /var/lib/mysql/tpch
docker compose exec myrocks     du -sh /var/lib/mysql/#rocksdb
docker compose exec columnstore du -sh /var/lib/columnstore/data1
```

Notes:
- `information_schema` reports 0 MB for ColumnStore tables, because ColumnStore keeps its data in its own
  extent files, and MyRocks sizes there are estimates. The report therefore compares the `du` values.
- `#rocksdb` holds all MyRocks databases, so the sysbench tables must already be cleaned up (Section 5 does this).
- MyRocks must be measured after its write-ahead log has been cleared. Right after the bulk load the directory
  held 2,523 MB, mostly WAL files; after `docker compose restart myrocks` it held 886 MB, and after a manual
  compaction (`SET GLOBAL rocksdb_compact_cf='default';`) 864 MB. The report uses the settled value.

---

## 8. Results and charts

Run in the Tools shell:
```bash
cd /bench
python scripts/parse_results.py
python scripts/make_charts.py
```

| Script | Reads | Writes |
|---|---|---|
| `scripts/parse_results.py` | `results/raw/*.txt` | `results/sysbench_runs.csv`, `sysbench_summary.csv`, `tpch_runs.csv`, `tpch_summary.csv`, `tpch_totals.csv`, `load.csv`, `index.csv`, `size_tables.csv`, `size_disk.csv` |
| `scripts/make_charts.py` | the CSVs | 7 PNGs in `charts/`: TPS, p95 latency, TPC-H total, TPC-H per query, load time, index build time, disk size |

Every reported number is the median of the 3 runs. `results/live_log.txt` is the console log of the last session: the disk-size measurements for MyRocks and
InnoDB, and the full TPC-H load, query runs and disk size for ColumnStore.

---

## 9. Reference and troubleshooting

### Common commands (Host)

| Command | Effect |
|---|---|
| `docker compose ps -a` | List all containers, including stopped ones |
| `docker compose up -d <service>` | Start a container in the background |
| `docker compose stop <service>` | Stop it (data is kept) |
| `docker compose logs <service>` | Show its log |
| `docker compose exec <service> mariadb -uroot -pbench` | Open a MariaDB prompt |
| `docker compose exec tools bash` | Open the Tools shell |
| `docker compose down` | Remove the containers (volumes are kept) |
| `docker compose down -v` | Also delete all volumes: every database and the TPC-H data |

### Troubleshooting

**`service "<name>" is not running`.** The container exited on start; `docker compose logs <name>` shows the
`[ERROR]` line, usually a typo in a `.cnf` file. A failed first start leaves a half-initialised volume, so after
fixing the file remove it (only while it holds no data):
```powershell
docker compose rm -f innodb
docker volume rm benchmarks_innodb-data
docker compose up -d innodb
```

**`failed to connect to the docker API`.** Docker Desktop is not running.

**MyRocks: `Number of locks held reached @@rocksdb_max_row_locks`.** The `EXTRA` setting in Section 6c prevents
this. If it still occurs, add `rocksdb_max_row_locks=100000000` to `conf/myrocks.cnf` and restart the container.

**ColumnStore: `LOAD DATA LOCAL` fails.** It worked in our runs. Otherwise, load the `.tbl` files with
ColumnStore's bulk loader, `cpimport`.

**ColumnStore memory.** ColumnStore sizes its cache from the machine's total RAM rather than a fixed setting,
so it could not be limited to 2 GB like the other engines. This is listed as a limitation in the report.
