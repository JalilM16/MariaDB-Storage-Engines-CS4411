# Benchmark Lab Build Guide (CS4411 MariaDB project)

**MariaDB version: 11.8 LTS for every engine.** The proposal said 12.3; we switched because ColumnStore
isn't packaged for 12.3.

## Rerunning from this repository

This guide records how the lab was built, step by step. **All the files it creates already exist in this
folder**, so to rerun the experiments you can skip the blocks that create files:

1. Step 0: install and start Docker Desktop.
2. In PowerShell, in this `benchmarks` folder: `docker compose build`
3. Steps 5 to 8: run the benchmarks, then rebuild the CSVs and charts.

Rerunning adds new lines to the files in `results/raw/`. Move the old ones out first, or the scripts will
mix the old and new runs.

---

# PART A: How this guide works (read once)

## A1. The 4 places you'll type things

Every block in this guide starts with a **WHERE** line telling you which of these to use.

| WHERE | What it is | How to know you're in it |
|---|---|---|
| **PowerShell** | The normal Windows terminal | The prompt starts with `PS J:\...>` |
| **MariaDB prompt** | The SQL prompt inside a database container | The prompt is `MariaDB [(none)]>` or `MariaDB [tpch]>` |
| **Tools shell** | A Linux terminal inside the tools container | The prompt looks like `root@a1b2c3d4:/bench#` |
| **VS Code** | Only for *reading* files (this guide, results) | n/a |

You never create files by hand. Every file is created by pasting a block into PowerShell.

## A2. Opening each place

### Open PowerShell in the right folder (do this at the start of every session)
1. Press the **Windows key**, type `powershell`, press **Enter**.
2. Paste this and press **Enter**:
```powershell
cd <path-to-this-repo>\benchmarks
```
3. The prompt should now end in `\benchmarks>`.

**Every `docker compose` command must be run from this folder**, because that's where `docker-compose.yml` is.

### Open a MariaDB prompt (from PowerShell)
```powershell
docker compose exec innodb mariadb -uroot -pbench
```
Replace `innodb` with `aria`, `myrocks` or `columnstore` for the other engines.
- Type SQL and end each statement with `;`
- Type `exit` and press Enter to go back to PowerShell.

### Open the tools shell (from PowerShell, after Step 4)
```powershell
docker compose exec tools bash
```
- This is Linux, so use Linux commands (`ls`, `cd`, `cat`).
- Type `exit` and press Enter to go back to PowerShell.

## A3. Copy and paste tips

- **Copy** a block from this guide in VS Code: select it, then **Ctrl+C**.
- **Paste** into PowerShell or the tools shell: **right-click** inside the window (or **Ctrl+V**).
- After pasting a multi-line block, press **Enter** once if the last line doesn't run by itself.
- **Copy only what's inside the grey box**, not the ```` ```powershell ```` marker lines.
- In the file-creating blocks, the line `'@ | Set-Content ...` **must start at the very beginning of its line**.
  Pasting keeps this right automatically; just don't add spaces.
- **Stop a running command:** press **Ctrl+C**.
- **A command seems stuck:** benchmark commands take minutes. Each step says how long to expect.

## A4. Before every session

1. **Open Docker Desktop** (Windows key → type `docker desktop` → Enter).
2. Wait until the **bottom-left corner** says **Engine running** (green). This takes about 30 seconds.
3. Open PowerShell and `cd` to the folder (A2).
4. Check Docker works:
```powershell
docker compose ps -a
```
✅ You should see a table listing your containers. `Exited (0)` means stopped cleanly, which is normal.
❌ `failed to connect to the docker API` means Docker Desktop isn't running yet. Wait, then try again.

---

# PART B: The build

## Step 0: Install Docker

Install Docker Desktop from https://www.docker.com/products/docker-desktop/ and start it.
If `docker` is "not recognized" in a new PowerShell window, add Docker Desktop's `resources\bin`
folder to your user PATH, then reopen PowerShell.

---

## Step 1: InnoDB + Aria

For reference, these are the files that already exist:

`conf\innodb.cnf`
```ini
[mariadb]
default_storage_engine=InnoDB
innodb_buffer_pool_size=2G
```
`conf\aria.cnf`
```ini
[mariadb]
default_storage_engine=Aria
aria_pagecache_buffer_size=2G
```
Each engine gets the same **2 GB cache**, which keeps the comparison fair.

To re-check them any time. **WHERE: PowerShell**
```powershell
docker compose up -d innodb
```
Wait 20 seconds, then:
```powershell
docker compose exec innodb mariadb -uroot -pbench -e "SELECT VERSION(); SHOW ENGINES;"
docker compose stop innodb
```
✅ `11.8.9-MariaDB` and InnoDB marked `DEFAULT`.

---

## Step 2: MyRocks

Files that already exist:
- `myrocks\Dockerfile`: MariaDB 11.8 plus the `mariadb-plugin-rocksdb` package.
- `conf\myrocks.cnf`: `default_storage_engine=ROCKSDB`, `rocksdb_block_cache_size=2G`.

The plugin package turns the engine on by itself, so no `plugin_load_add` line is needed.

---

## Step 3: ColumnStore (about 10 minutes)

### Why ColumnStore needs extra work
Installing the plugin alone **fails**: the first start crashes with `DBRM is read only!`.
ColumnStore isn't a simple plugin. It runs **6 helper processes of its own**
(workernode, controllernode, PrimProc, WriteEngineServer, DMLProc, DDLProc), and they must be running
*before* MariaDB starts. A normal Linux server starts them with systemd; Docker has no systemd. So we add a
**startup script** that:
1. starts the 6 processes in order,
2. creates ColumnStore's internal catalog on the very first start,
3. starts MariaDB normally,
4. when stopped, saves ColumnStore's **block map (BRM)**, its record of where each column's data
   lives, so the data survives restarts.

*(Report material: this is the pluggable architecture in action. ColumnStore runs its own engine
processes beside MariaDB's server layer and is reached through the same handler API.)*

### 3a. Create the startup script
**WHERE: PowerShell** (in the `benchmarks` folder). Copy this **whole** block, paste it, press Enter:
```powershell
@'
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
'@ | Set-Content -Encoding ascii columnstore\columnstore-start.sh
```
✅ No output means it worked. Check the file exists:
```powershell
Get-ChildItem columnstore
```
✅ You should see `columnstore-start.sh` listed.

### 3b. Create the Dockerfile
**WHERE: PowerShell**
```powershell
@'
FROM mariadb:11.8
RUN apt-get update && apt-get install -y mariadb-plugin-columnstore procps \
 && rm -rf /var/lib/apt/lists/*
COPY columnstore-start.sh /usr/local/bin/columnstore-start.sh
RUN sed -i 's/\r$//' /usr/local/bin/columnstore-start.sh && chmod +x /usr/local/bin/columnstore-start.sh
ENTRYPOINT ["columnstore-start.sh"]
CMD ["mariadbd"]
'@ | Set-Content -Encoding ascii columnstore\Dockerfile
```
✅ `Get-ChildItem columnstore` now shows **two** files: `columnstore-start.sh` and `Dockerfile`.

What the lines do:
- `FROM`: start from MariaDB 11.8.
- `RUN apt-get`: install ColumnStore. `procps` provides `pkill`, used when stopping.
- `COPY`: put the startup script inside the image.
- `sed`: converts Windows line endings to Linux ones. Without it, a script saved on Windows fails in Linux.
- `ENTRYPOINT`: run our script instead of the normal MariaDB startup.

### 3c. Replace docker-compose.yml with the 4-engine version
**WHERE: PowerShell**
```powershell
@'
services:
  innodb:
    image: mariadb:11.8
    ports: ["3307:3306"]
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - ./conf/innodb.cnf:/etc/mysql/conf.d/bench.cnf:ro
      - innodb-data:/var/lib/mysql

  aria:
    image: mariadb:11.8
    ports: ["3308:3306"]
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - ./conf/aria.cnf:/etc/mysql/conf.d/bench.cnf:ro
      - aria-data:/var/lib/mysql

  myrocks:
    build: ./myrocks
    ports: ["3309:3306"]
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - ./conf/myrocks.cnf:/etc/mysql/conf.d/bench.cnf:ro
      - myrocks-data:/var/lib/mysql

  columnstore:
    build: ./columnstore
    ports: ["3310:3306"]
    shm_size: 512m
    stop_grace_period: 60s
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - columnstore-mysql:/var/lib/mysql
      - columnstore-data:/var/lib/columnstore

volumes:
  innodb-data:
  aria-data:
  myrocks-data:
  columnstore-mysql:
  columnstore-data:
'@ | Set-Content -Encoding ascii docker-compose.yml
```
Then check it:
```powershell
docker compose config --services
```
✅ It prints 4 names: `innodb`, `aria`, `myrocks`, `columnstore` (any order).
❌ An error mentioning `yaml` means the paste changed the spacing. Paste the block again.

What's new in the `columnstore` service:
- `shm_size: 512m`: ColumnStore's processes share memory, and Docker's default (64 MB) is too small.
- `stop_grace_period: 60s`: gives the script time to save the block map on stop. **Don't remove this.**
  The default of 10 s can cut off the save and damage the data.
- **Two volumes:** `/var/lib/mysql` holds MariaDB's files; `/var/lib/columnstore` holds the column data.

### 3d. Build and start ColumnStore
**WHERE: PowerShell**
```powershell
docker compose build columnstore
```
⏱️ 2–3 minutes. Lots of text scrolls by; lines in red are normal.
✅ The last lines say `Built` or `naming to docker.io/library/benchmarks-columnstore`.

Then start it:
```powershell
docker compose up -d columnstore
```
✅ `Container benchmarks-columnstore-1 Started`.

**Wait 45 seconds** (ColumnStore starts more slowly than the others), then check the log:
```powershell
docker compose logs columnstore | Select-String "columnstore-start|ready for connections"
```
✅ You should see:
```
[columnstore-start] loading saved block map (BRM)
[columnstore-start] starting ColumnStore processes
[columnstore-start] creating system catalog (first start)
... mariadbd: ready for connections.
```
A line `ERROR: ...BRM_saves_current does not exist` is **normal on the first start only**: nothing has been saved yet.

### 3e. Test it
**WHERE: PowerShell**, to open the MariaDB prompt:
```powershell
docker compose exec columnstore mariadb -uroot -pbench
```
**WHERE: MariaDB prompt** (`MariaDB [(none)]>`). Paste:
```sql
SELECT VERSION();
SELECT ENGINE, SUPPORT FROM information_schema.ENGINES WHERE ENGINE='Columnstore';
CREATE DATABASE test_cs;
CREATE TABLE test_cs.t (a INT, b VARCHAR(20)) ENGINE=Columnstore;
INSERT INTO test_cs.t VALUES (1,'one'),(2,'two');
SELECT * FROM test_cs.t;
SELECT SUM(a) FROM test_cs.t;
exit
```
✅ The version is `11.8.9-MariaDB...`, Columnstore shows `YES`, the SELECT shows both rows, and SUM is `3`.
(`YES`, not `DEFAULT`, is correct. ColumnStore isn't the default engine; you'll write `ENGINE=Columnstore` on tables.)

### 3f. Restart test (checks the data survives a stop)
**WHERE: PowerShell**
```powershell
docker compose stop columnstore
docker compose up -d columnstore
```
⏱️ Stopping takes up to 20 seconds (it's saving the block map). Wait 45 seconds after `up`, then:
```powershell
docker compose exec columnstore mariadb -uroot -pbench -e "SELECT * FROM test_cs.t;"
```
✅ The two rows are still there. Clean up and stop:
```powershell
docker compose exec columnstore mariadb -uroot -pbench -e "DROP DATABASE test_cs;"
docker compose stop columnstore
```
🎉 **Step 3 done.** All 4 engines are working.

---

## Step 4: Tools container (about 5 minutes)

The tools container is a Linux box with **sysbench**, **dbgen/qgen** (TPC-H) and **Python**
(pandas, matplotlib, MariaDB Connector/Python), so nothing gets installed on Windows.

### 4a. Create the Dockerfile
**WHERE: PowerShell**
```powershell
@'
FROM ubuntu:24.04
RUN apt-get update && apt-get install -y sysbench mariadb-client build-essential git \
    python3-venv python3-dev libmariadb-dev && rm -rf /var/lib/apt/lists/*
RUN git clone https://github.com/electrum/tpch-dbgen /opt/dbgen && make -C /opt/dbgen
RUN python3 -m venv /venv && /venv/bin/pip install mariadb pandas matplotlib
ENV PATH="/venv/bin:$PATH"
WORKDIR /bench
'@ | Set-Content -Encoding ascii tools\Dockerfile
```
(`python3-dev` is required. Without it, installing the `mariadb` Python library fails.)

### 4b. Final docker-compose.yml (4 engines + tools)
**WHERE: PowerShell**
```powershell
@'
services:
  innodb:
    image: mariadb:11.8
    ports: ["3307:3306"]
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - ./conf/innodb.cnf:/etc/mysql/conf.d/bench.cnf:ro
      - innodb-data:/var/lib/mysql

  aria:
    image: mariadb:11.8
    ports: ["3308:3306"]
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - ./conf/aria.cnf:/etc/mysql/conf.d/bench.cnf:ro
      - aria-data:/var/lib/mysql

  myrocks:
    build: ./myrocks
    ports: ["3309:3306"]
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - ./conf/myrocks.cnf:/etc/mysql/conf.d/bench.cnf:ro
      - myrocks-data:/var/lib/mysql

  columnstore:
    build: ./columnstore
    ports: ["3310:3306"]
    shm_size: 512m
    stop_grace_period: 60s
    environment: { MARIADB_ROOT_PASSWORD: bench }
    volumes:
      - columnstore-mysql:/var/lib/mysql
      - columnstore-data:/var/lib/columnstore

  tools:
    build: ./tools
    command: sleep infinity
    volumes:
      - ./:/bench
      - tpch-data:/data

volumes:
  innodb-data:
  aria-data:
  myrocks-data:
  columnstore-mysql:
  columnstore-data:
  tpch-data:
'@ | Set-Content -Encoding ascii docker-compose.yml

docker compose config --services
```
✅ It prints 5 names, now including `tools`.

What the tools volumes mean:
- `./:/bench`: your Windows `benchmarks` folder appears inside the container as `/bench`.
  Anything saved to `/bench/results` shows up in `benchmarks\results` on Windows.
- `tpch-data:/data`: a Docker volume for the 1 GB TPC-H data files. It's faster than the J: drive and isn't cluttered with files.

### 4c. Build and test
**WHERE: PowerShell**
```powershell
docker compose build tools
```
⏱️ About 2 minutes. ✅ It ends with `Built`.
```powershell
docker compose up -d innodb tools
```
Wait 20 seconds, then open the tools shell:
```powershell
docker compose exec tools bash
```
✅ The prompt changes to `root@...:/bench#`.

**WHERE: Tools shell**
```bash
sysbench --version
mariadb -h innodb -uroot -pbench -e "SELECT VERSION();"
python -c "import mariadb, pandas, matplotlib; print('python OK')"
ls /opt/dbgen/dbgen /opt/dbgen/qgen
exit
```
✅ Expected output: `sysbench 1.0.20`, then `11.8.9-MariaDB-ubu2404`, then `python OK`, then the two dbgen paths.

### How the containers talk to each other
Inside Docker, the tools container reaches each engine by its **service name** on port **3306**:
`-h innodb`, `-h aria`, `-h myrocks`, `-h columnstore`.
(Ports 3307–3310 are only for connecting from Windows, e.g. with DBeaver or HeidiSQL.)

### ⚖️ Fairness rule: one engine at a time
Only run **one engine** (plus `tools`) during a benchmark. Otherwise the engines fight over CPU and RAM and the numbers are wrong.

**WHERE: PowerShell**: switching engines looks like this:
```powershell
docker compose stop innodb
docker compose up -d myrocks
```
Check that only the one you want is running:
```powershell
docker compose ps
```
✅ It lists just `tools` and the one engine.

---

## Step 5: sysbench OLTP (tests H1). About 10 minutes per engine

### What you're doing
sysbench creates 4 tables × 100,000 rows, then hammers the engine for 60 seconds with 8 simulated users.
It does that for 3 tests, 3 times each:

| Test | Simulates |
|---|---|
| `oltp_point_select` | "Get product #123", over and over: index lookups |
| `oltp_read_write` | A typical app: reads + updates in transactions |
| `oltp_write_only` | Write-heavy work: updates, deletes, inserts |

Each run's full output is saved to `benchmarks\results\raw\`, so nothing is lost and Step 8 can read it.

### 5a. Start one engine
**WHERE: PowerShell**: e.g. InnoDB first:
```powershell
docker compose up -d innodb tools
docker compose ps
```
✅ Only `innodb` and `tools` are running. Wait 20 seconds, then:
```powershell
docker compose exec tools bash
```

### 5b. Run the 3 tests × 3 runs
**WHERE: Tools shell.** First set which engine you're testing. **Edit the 2 lines to match the engine:**

| Engine | `HOST=` | `ENGINE=` |
|---|---|---|
| InnoDB | `innodb` | `innodb` |
| Aria | `aria` | `aria` |
| MyRocks | `myrocks` | `rocksdb` |
| ColumnStore | `columnstore` | `columnstore` |

```bash
HOST=innodb
ENGINE=innodb
echo "testing $ENGINE on $HOST"
```
✅ It must print `testing innodb on innodb` (or your engine).
⚠️ **These settings are forgotten every time you `exit` the tools shell.** Set them again each time you re-enter.
If the echo prints `testing  on`, they're empty: sysbench will fail with `No MySQL hosts specified` and create
junk files named `sysbench__...` (double underscore). Delete those files and set the 2 lines again.

Then paste this whole block (the same for every engine):
```bash
if [ -z "$HOST" ] || [ -z "$ENGINE" ]; then echo "STOP: set HOST and ENGINE first (see above)"; else
mkdir -p /bench/results/raw
mariadb -h $HOST -uroot -pbench -e "CREATE DATABASE IF NOT EXISTS sbtest;"
COMMON="--db-driver=mysql --mysql-host=$HOST --mysql-user=root --mysql-password=bench \
 --mysql-db=sbtest --mysql-storage-engine=$ENGINE --tables=4 --table-size=100000 \
 --mysql-ignore-errors=1213,1020,1205,1062"
for TEST in ${TESTS:-oltp_point_select oltp_read_write oltp_write_only}; do
  echo "### preparing $TEST on $ENGINE"
  sysbench $TEST $COMMON prepare > /dev/null
  for RUN in 1 2 3; do
    echo "== $ENGINE  $TEST  run $RUN"
    sysbench $TEST $COMMON --threads=8 --time=60 --percentile=95 run \
      | tee /bench/results/raw/sysbench_${ENGINE}_${TEST}_run${RUN}.txt \
      | grep -E "transactions:|ignored errors|95th percentile"
  done
  sysbench $TEST $COMMON cleanup > /dev/null
done
echo "### DONE $ENGINE"
fi
```
About `--mysql-ignore-errors`: sysbench normally skips and retries deadlocks (1213) and lock timeouts (1020, 1205).
We add **1062 = duplicate key**, which happens on **Aria** because it has no real transactions: two users can
delete and re-insert the same row at the same moment. The `ignored errors` line shows how often each engine hit
these. **Record it; it's a finding** (InnoDB: only deadlocks; Aria: many duplicates).
To rerun just some tests, set e.g. `TESTS="oltp_read_write oltp_write_only"` before the block.
⏱️ About 10 minutes (9 runs × 60 s + setup). You'll see two lines per run, like:
```
== innodb  oltp_read_write  run 1
    transactions:                        8175   (816.95 per sec.)    ← TPS (higher = better)
         95th percentile:                        7.56                ← p95 latency in ms (lower = better)
```
✅ It ends with `### DONE innodb`, and `benchmarks\results\raw\` has 9 new `.txt` files.

### 5c. Next engine
**WHERE: Tools shell** → type `exit`.
**WHERE: PowerShell** → swap the engine:
```powershell
docker compose stop innodb
docker compose up -d aria
docker compose exec tools bash
```
Repeat 5b with the next row of the table (Aria, then MyRocks, then ColumnStore).
For ColumnStore, start it and wait **45 seconds** before running.

### Expected surprises (these are findings, not mistakes; write them down)
- **ColumnStore fails at `prepare` (confirmed 2026-11-28).** sysbench's table has a `PRIMARY KEY`, and ColumnStore
  refuses it: `error 1069: Too many keys specified; max 0 keys allowed`. Every run then fails with
  `Table 'sbtest.sbtest1' doesn't exist`. The error is saved in `results\findings\sysbench_columnstore_prepare_error.txt`.
  It shows ColumnStore isn't built for OLTP, and it goes in the report.
- **Aria's TPS barely rises with more users.** Table-level locking makes writers queue up behind each other.

---

## Step 6: TPC-H (tests H3). About 1 hour total

**Engines: InnoDB, MyRocks, ColumnStore** (the proposal doesn't include Aria here).

### 6a. Generate the data (once, about 2 minutes)
**WHERE: Tools shell** (any engine can be running):
```bash
mkdir -p /data && cd /data
/opt/dbgen/dbgen -s 1 -b /opt/dbgen/dists.dss -f
ls -lh /data
cd /bench
```
✅ 8 `.tbl` files. `lineitem.tbl` is about 750 MB, and the total about 1 GB. `-s 1` = **scale factor 1**.

### 6b. Make the schema, index and query files (once)

**① Schemas: WHERE: Tools shell**
```bash
mkdir -p /bench/tpch && cd /bench/tpch
tr 'A-Z' 'a-z' < /opt/dbgen/dss.ddl | sed 's/;\s*$/ ENGINE=InnoDB;/'      > schema_innodb.sql
tr 'A-Z' 'a-z' < /opt/dbgen/dss.ddl | sed 's/;\s*$/ ENGINE=ROCKSDB;/'     > schema_myrocks.sql
tr 'A-Z' 'a-z' < /opt/dbgen/dss.ddl | sed 's/;\s*$/ ENGINE=Columnstore;/' > schema_columnstore.sql
grep -c ENGINE= schema_*.sql
cd /bench
```
✅ Each file shows `:8` (8 tables).
What it does: takes TPC-H's table definitions, makes the names lowercase, and adds `ENGINE=...` to each table.
They have **no indexes yet**. Those are added after loading, so their build time can be measured.

**② Index file: WHERE: PowerShell** (open a second PowerShell window in the benchmarks folder, or `exit` the tools shell first):
```powershell
@'
ALTER TABLE region   ADD PRIMARY KEY (r_regionkey);
ALTER TABLE nation   ADD PRIMARY KEY (n_nationkey);
ALTER TABLE part     ADD PRIMARY KEY (p_partkey);
ALTER TABLE supplier ADD PRIMARY KEY (s_suppkey);
ALTER TABLE partsupp ADD PRIMARY KEY (ps_partkey, ps_suppkey);
ALTER TABLE customer ADD PRIMARY KEY (c_custkey);
ALTER TABLE orders   ADD PRIMARY KEY (o_orderkey);
ALTER TABLE lineitem ADD PRIMARY KEY (l_orderkey, l_linenumber);
CREATE INDEX idx_n_regionkey ON nation(n_regionkey);
CREATE INDEX idx_s_nationkey ON supplier(s_nationkey);
CREATE INDEX idx_ps_suppkey  ON partsupp(ps_suppkey);
CREATE INDEX idx_c_nationkey ON customer(c_nationkey);
CREATE INDEX idx_o_custkey   ON orders(o_custkey);
CREATE INDEX idx_o_orderdate ON orders(o_orderdate);
CREATE INDEX idx_l_partsupp  ON lineitem(l_partkey, l_suppkey);
CREATE INDEX idx_l_shipdate  ON lineitem(l_shipdate);
'@ | Set-Content -Encoding ascii tpch\indexes.sql
```
These are the primary keys plus the indexes the join and filter columns need.
**They're essential:** in testing, query 8 ran for over 9 minutes *on a tiny dataset* without them,
and with them all 22 queries finished in under a second.
(InnoDB stores rows in primary-key order, a clustered B+ tree, so adding the primary key rebuilds the whole table.
Good to mention in the report.)

**③ Query generator: WHERE: PowerShell**
```powershell
@'
"""Generate the 22 TPC-H queries with qgen and fix them so MariaDB can run them.

qgen is built for Oracle, so its output has 2 things MariaDB doesn't understand:
  1. "interval '90' day (3)"  -> MariaDB wants "interval '90' day"
  2. "where rownum <= 100;"   -> Oracle's way to limit rows; MariaDB uses "LIMIT 100"
Run inside the tools container:  python /bench/tpch/make_queries.py
Output: /bench/tpch/queries/q1.sql ... q22.sql
"""
import os, re, subprocess

DBGEN = "/opt/dbgen"
OUT = "/bench/tpch/queries"
os.makedirs(OUT, exist_ok=True)

for i in range(1, 23):
    sql = subprocess.run(["./qgen", "-d", str(i)], cwd=DBGEN, capture_output=True, text=True,
                         env={**os.environ, "DSS_QUERY": "queries"}).stdout
    sql = sql.replace("day (3)", "day")                      # fix 1
    m = re.search(r"\n\s*where rownum <= (-?\d+);\s*$", sql)  # fix 2
    if m:
        sql = sql[:m.start()]
        n = int(m.group(1))
        if n > 0:                                            # add LIMIT to the last statement
            sql = re.sub(r";\s*$", f"\nLIMIT {n};", sql.rstrip())
    with open(f"{OUT}/q{i}.sql", "w") as f:
        f.write(sql.strip() + "\n")
    print(f"q{i}.sql written")
'@ | Set-Content -Encoding ascii tpch\make_queries.py
```
Then **WHERE: Tools shell**:
```bash
python /bench/tpch/make_queries.py
```
✅ It prints `q1.sql written` … `q22.sql written`. The queries are now in `benchmarks\tpch\queries\` (open them in VS Code to read them).
`-d` means "use TPC-H's default parameter values", so every engine runs exactly the same queries.

### 6c. Load, index and query one engine
**WHERE: PowerShell**: start the engine (InnoDB first), e.g.:
```powershell
docker compose stop aria myrocks columnstore
docker compose up -d innodb tools
docker compose exec tools bash
```
**WHERE: Tools shell.** Set the engine. **Edit the 2 lines:**

| Engine | `HOST=` | `S=` |
|---|---|---|
| InnoDB | `innodb` | `innodb` |
| MyRocks | `myrocks` | `myrocks` |
| ColumnStore | `columnstore` | `columnstore` |

```bash
HOST=innodb
S=innodb
echo "engine: $S on $HOST"
```
✅ It must print `engine: innodb on innodb`. ⚠️ As in Step 5, these are forgotten when you `exit`, so set them again
each time. If you see a file named `load_.txt` (nothing between `_` and `.txt`), the settings were empty. Delete it.

Then paste each of the 3 blocks below in order.

**① Load (gives you the *load time* metric).** ⏱️ About 2–10 minutes depending on the engine:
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
✅ One line per table with its load time in ms, then `lineitem_rows` = **6001215**.
(`rocksdb_commit_in_the_middle` is for MyRocks only: it commits during the big load instead of holding 6 million rows in one transaction.)

**② Build indexes (gives you *index build time*). Skip this for ColumnStore**, which has no indexes (that's a finding):
```bash
tr -d '\r' < /bench/tpch/indexes.sql | grep . | while read -r stmt; do
  s=$(date +%s%N)
  mariadb -h $HOST -uroot -pbench tpch -e "$EXTRA $stmt"
  echo "$(( ($(date +%s%N)-s)/1000000 )) ms  $stmt" | tee -a /bench/results/raw/index_$S.txt
done
mariadb -h $HOST -uroot -pbench tpch -e "ANALYZE TABLE region, nation, part, supplier, partsupp, customer, orders, lineitem;" > /dev/null
echo "### indexes done"
```
✅ 16 lines with timings, then `### indexes done`. ⏱️ About 5–15 minutes; the lineitem lines are the slow ones.
(`ANALYZE TABLE` refreshes the statistics the optimizer uses; see Section 5 of the report.)

**③ Run the 22 queries × 3 runs (gives you *query latency*):**
```bash
for RUN in 1 2 3; do
  for i in $(seq 1 22); do
    s=$(date +%s%N)
    if timeout 900 mariadb -h $HOST -uroot -pbench tpch < /bench/tpch/queries/q$i.sql > /dev/null 2>/tmp/err
      then r=OK; else r="FAIL $(head -c 150 /tmp/err)"; fi
    echo "run$RUN q$i $(( ($(date +%s%N)-s)/1000000 )) ms $r" | tee -a /bench/results/raw/tpch_$S.txt
  done
done
echo "### queries done"
```
✅ 66 lines like `run1 q1 2345 ms OK`. ⏱️ 5–30 minutes depending on the engine.
- Each query gets at most **15 minutes** (`timeout 900`). A `FAIL` with an empty message means it hit the time limit.
- A `FAIL` with an error message means the engine can't run that query. **Both are findings: keep them.**

### 6d. Next engine
**WHERE: Tools shell** → `exit`. **WHERE: PowerShell** → `docker compose stop innodb`, then `docker compose up -d myrocks`
(or `columnstore`, waiting 45 s). Open the tools shell again and repeat 6c with the next row of the table.

**If you rerun an engine**, first delete its old result files in `benchmarks\results\raw\`
(e.g. `load_innodb.txt`). The blocks *add* to files, so old and new numbers would mix.

---

## Step 7: Disk size (tests H2). About 5 minutes per engine

Do this right after 6c, while the engine still holds the loaded and indexed TPC-H data.

**① What MariaDB reports. WHERE: Tools shell** (with `HOST` and `S` still set from 6c):
```bash
mariadb -h $HOST -uroot -pbench -e "
SELECT table_name, engine,
       ROUND(data_length/1024/1024,1)  AS data_mb,
       ROUND(index_length/1024/1024,1) AS index_mb,
       ROUND((data_length+index_length)/1024/1024,1) AS total_mb
FROM information_schema.TABLES WHERE table_schema='tpch' ORDER BY total_mb DESC;" \
| tee /bench/results/raw/size_$S.txt
```

**② What's actually on disk. WHERE: PowerShell** (pick the line for the engine you're measuring):
```powershell
docker compose exec innodb      du -sh /var/lib/mysql/tpch
docker compose exec myrocks     du -sh /var/lib/mysql/#rocksdb
docker compose exec columnstore du -sh /var/lib/columnstore/data1
```
Write that number at the bottom of `results\raw\size_<engine>.txt` (open it in VS Code).

Why both numbers:
- MyRocks' `information_schema` sizes are **estimates**.
- ColumnStore often reports **0** there.
- `du` measures the real files, so it's the fairer comparison. Use `du` for the H2 chart and mention the difference in the report.
- For MyRocks, `#rocksdb` holds *all* its databases, so sysbench's `sbtest` must already be cleaned up (5b does that).
- **MyRocks: measure `du` after a restart (confirmed 2026-11-29).** Right after the bulk load, `#rocksdb` held 2,523 MB,
  mostly write-ahead log (WAL) files. After `docker compose restart myrocks`, it was 886 MB, and after a manual
  compaction (`SET GLOBAL rocksdb_compact_cf='default';`) 864 MB. Use the settled number, and mention the
  temporary WAL growth in the report: it's typical of LSM-tree engines.

---

## Step 8: Python scripts → CSVs and charts

All the raw numbers are now in `benchmarks\results\raw\*.txt`. The scripts turn them into tables and charts.

| File in `benchmarks\scripts\` | Reads | Writes |
|---|---|---|
| `parse_results.py` | `results\raw\*.txt` | `results\sysbench_runs.csv`, `sysbench_summary.csv`, `tpch_runs.csv`, `tpch_summary.csv`, `tpch_totals.csv`, `load.csv`, `index.csv`, `size_tables.csv`, `size_disk.csv` |
| `make_charts.py` | the CSVs | PNGs in `charts\`: TPS per engine, p95 latency, TPC-H query times, load time, index build time, disk size |

- Take the **median of the 3 runs** for each number.
- Run the scripts in the **tools shell**:
```bash
cd /bench
python scripts/parse_results.py
python scripts/make_charts.py
```
- The charts appear in `benchmarks\charts\` on Windows, ready for the report and slides.

---

# PART C: Reference

## Everyday Docker commands. WHERE: PowerShell, in the benchmarks folder

| Command | What it does |
|---|---|
| `docker compose ps` | Shows running containers |
| `docker compose ps -a` | Shows all containers, including stopped ones |
| `docker compose up -d innodb` | Starts a container in the background |
| `docker compose stop innodb` | Stops it (**data is kept**) |
| `docker compose logs innodb` | Shows its log. **Read this first when anything fails** |
| `docker compose build myrocks` | Rebuilds after editing a Dockerfile |
| `docker compose exec innodb mariadb -uroot -pbench` | Opens a MariaDB prompt |
| `docker compose exec tools bash` | Opens the tools shell |
| `docker compose down` | Stops and removes containers (**data volumes are kept**) |
| `docker compose down -v` | ⚠️ **Also deletes all database data and the TPC-H files.** Only for a full fresh start |

## Logins

| | Value |
|---|---|
| User | `root` |
| Password | `bench` |
| From Windows | `127.0.0.1` port 3307 (InnoDB) / 3308 (Aria) / 3309 (MyRocks) / 3310 (ColumnStore) |
| From the tools container | host `innodb` / `aria` / `myrocks` / `columnstore`, port 3306 |

## Troubleshooting

**`service "xyz" is not running`.** The container crashed on start.
1. `docker compose ps -a` shows `Exited (1)`.
2. `docker compose logs xyz` → find the line with `[ERROR]`. It's usually a typo in a `.cnf` file.
3. Fix the file. Because a failed first start leaves a half-made data volume, wipe it **(only while it's still empty)**:
```powershell
docker compose rm -f innodb
docker volume rm benchmarks_innodb-data
docker compose up -d innodb
```

**`failed to connect to the docker API`.** Docker Desktop isn't running. Open it and wait for "Engine running".

**`docker` is not recognized.** See Step 0.

**MyRocks: `Number of locks held reached @@rocksdb_max_row_locks`** (during load or index build).
The `EXTRA` line in 6c should prevent this. If it still happens, raise the limit. **WHERE: PowerShell**:
```powershell
Add-Content -Encoding ascii conf\myrocks.cnf "rocksdb_max_row_locks=100000000"
docker compose restart myrocks
```
then rerun the block that failed.

**ColumnStore: `LOAD DATA LOCAL` fails or is very slow.** ColumnStore's own bulk loader is `cpimport`.
In our runs `LOAD DATA LOCAL` worked; if it fails, load the `.tbl` files with `cpimport` instead.

**ColumnStore: a query fails with `IDB-...` / "not supported".** ColumnStore doesn't support every SQL feature
(e.g. some correlated subqueries). **Don't fix it: record it.** It's a finding about the engine.

**A TPC-H query hits the 15-minute limit on one engine.** Also a finding. Record it as "> 900 s" in the results.

**ColumnStore memory note (for the report's limitations section).** ColumnStore sizes its cache from the
machine's total RAM, not a fixed 2 GB setting like the other engines. Mention it as a limitation.
