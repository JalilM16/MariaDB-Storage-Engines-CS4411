# An Architectural and Performance Analysis of Pluggable Storage Engines in MariaDB

CS 4411/9538 Databases II, Western University, Fall 2026.
Group: Jalil Matthews, Fin Faniyi, Sviatoslav Kolodii.

We compare four MariaDB storage engines (InnoDB, Aria, MyRocks and ColumnStore) on the same server
version, with the same data and the same workloads. This repository has everything needed to rerun the
experiments in our report.

## What's in this repository

| Folder | Report section | Contents |
|---|---|---|
| [`benchmarks/`](benchmarks/) | 7 Performance Case Study | Docker lab (one container per engine), sysbench OLTP runs, TPC-H SF1 load, index build and 22 queries, disk-size measurements, raw results, CSVs and charts |
| [`experiments/query_and_transactions/`](experiments/query_and_transactions/) | 5 Query Processing, 6 Transactions | Optimizer/statistics experiments (engine statistics, plans and `r_rows` per engine, histograms) and transaction experiments (rollback, isolation levels, concurrent writes, lost updates, simulated crash) on InnoDB, Aria and MyRocks. Run natively on Windows with MariaDB 11.8.10, because Docker could not start on that PC; the Docker setup is included too |

The presentation demo uses a separate application, an online store (C++/Qt) built on MariaDB with InnoDB:
https://github.com/Samkolodii/OnlineStoreCS4411

## Software

- MariaDB 11.8 LTS (11.8.9 in Docker for the benchmarks). Our proposal named 12.3, but ColumnStore is not
  packaged for 12.3, so every engine runs on 11.8.
- ColumnStore 25.10.6, MyRocks from the `mariadb-plugin-rocksdb` package.
- sysbench 1.0.20, TPC-H `dbgen`/`qgen` (github.com/electrum/tpch-dbgen), Python 3 with pandas and matplotlib.
- Docker Desktop with Docker Compose.

## Rerunning the benchmarks (short version)

Full step-by-step instructions are in [`benchmarks/BUILD_GUIDE.md`](benchmarks/BUILD_GUIDE.md).

```powershell
cd benchmarks
docker compose build          # builds the MyRocks, ColumnStore and tools images
docker compose up -d tools    # sysbench, dbgen/qgen and Python live here
docker compose up -d innodb   # start ONE engine at a time (innodb, aria, myrocks or columnstore)
docker compose exec tools bash
```

Then follow Steps 5 to 8 of the guide: sysbench, TPC-H, disk size, and finally

```bash
python scripts/parse_results.py   # raw results -> CSVs
python scripts/make_charts.py     # CSVs -> charts/
```

Only one engine container should run at a time, so the engines don't compete for CPU, memory or disk.

## Data

- **sysbench** creates its own tables (4 x 100,000 rows) when it runs.
- **TPC-H** data is not stored here because it is about 1 GB. `dbgen -s 1` in the tools container regenerates
  the exact same dataset (Step 6a of the guide).

## Results at a glance

| | InnoDB | MyRocks | Aria | ColumnStore |
|---|---|---|---|---|
| sysbench read/write TPS | **1,465** | 604 | 415 | cannot run (no indexes allowed) |
| TPC-H, 22 queries (s) | 99.7 | 121.2 | not tested | **12.5** |
| TPC-H on disk (MB) | 1,576 | 864 | not tested | **511** |

All numbers are medians of 3 runs. See [`benchmarks/RESULTS_SUMMARY.md`](benchmarks/RESULTS_SUMMARY.md) and the
CSVs in `benchmarks/results/` for everything else.

## Logins (local containers only)

User `root`, password `bench`. Ports 3307 (InnoDB), 3308 (Aria), 3309 (MyRocks), 3310 (ColumnStore).
