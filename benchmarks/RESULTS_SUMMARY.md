# Benchmark results summary (Jalil): for the report

**Setup:** MariaDB **11.8.9** (not 12.3: ColumnStore isn't packaged for 12.3), one Docker container per engine,
one engine running at a time, same 2 GB cache for InnoDB / Aria / MyRocks. ColumnStore 25.10.6 sizes its own
memory from total RAM (a limitation to mention). Laptop: 8 cores, 32 GB RAM. Every number is the **median of 3 runs**.

## 1. OLTP: sysbench (tests H1: "InnoDB and MyRocks lead on OLTP") ✅ SUPPORTED
4 tables × 100,000 rows, 8 threads, 60 s per run. Charts: `sysbench_tps.png`, `sysbench_p95_ms.png`

| Engine | point_select TPS | p95 | read_write TPS | p95 | write_only TPS | p95 |
|---|---|---|---|---|---|---|
| InnoDB | **55,938** | **0.19 ms** | **1,465** | **8.58 ms** | **3,854** | **2.86 ms** |
| MyRocks | 47,522 | 0.23 ms | 604 | 20.74 ms | 2,229 | 5.57 ms |
| Aria | 34,368 | 0.42 ms | 415 | 32.53 ms | 814 | 18.95 ms |
| ColumnStore | cannot run | | | | | |

## 2. Analytics: TPC-H, scale factor 1, about 1 GB, 22 queries (tests H3: "ColumnStore leads on analytics") ✅ STRONGLY SUPPORTED
Charts: `tpch_total.png`, `tpch_per_query.png`

| Engine | Total of 22 query medians | Queries won | Failed |
|---|---|---|---|
| ColumnStore | **12.5 s** | **16** | 0 |
| InnoDB | 99.7 s | 6 | 0 |
| MyRocks | 121.2 s | 0 | 0 |

- ColumnStore's biggest wins are large scans and aggregates: Q1 1.3 s vs 8.4 s (InnoDB); Q6 0.1 s vs 1.2 s; Q21 1.4 s vs 66.1 s.
- InnoDB wins the small, selective queries (Q4, Q11, Q17, Q19, Q20, Q22), where an index finds a few rows
  faster than ColumnStore can scan.

## 3. Storage (tests H2: "MyRocks uses the least storage") ❌ NOT SUPPORTED
Chart: `disk_size.png`. Size on disk measured with `du`, including data and indexes:

| Engine | On disk | vs InnoDB |
|---|---|---|
| ColumnStore | **511 MB** | −68% |
| MyRocks | 864 MB | −45% |
| InnoDB | 1,576 MB | n/a |

Why: ColumnStore compresses each column separately and stores **no indexes**. MyRocks is still the
smallest of the **row-store** engines thanks to LSM compression.
Note: right after the bulk load, MyRocks used 2,523 MB, mostly write-ahead-log (WAL) files. They were
cleared at restart, and the settled size after compaction is 864 MB. This is typical LSM-tree behaviour.

## 4. Load and index build
Charts: `load_time.png`, `index_build_time.png`

| Engine | Load 8 tables | Build 16 indexes (8 PKs + 8 secondary) |
|---|---|---|
| InnoDB | **42 s** | **90 s** |
| ColumnStore | 69 s | n/a: allows no indexes |
| MyRocks | 141 s | 177 s |

Indexes were built **after** loading, so their build time could be measured. Without them, InnoDB's multi-join
queries effectively never finish (Q8 ran for over 9 minutes even on a 10 MB test dataset).

## 5. Findings for the transaction / architecture sections (`findings` folder)
1. **Aria has no real transactions.** sysbench's write tests delete and re-insert the same row inside a
   transaction. On Aria, two users can interleave between the delete and the insert, giving
   `Duplicate entry ... for key 'PRIMARY'`. The first runs **crashed** on this (`sysbench_aria_*.txt`).
   With the error counted instead: about 3 per read_write run and about 13 per write_only run.
   InnoDB never hits it, because row locks hold until commit. Its "ignored errors" are **deadlocks**
   (about 14/s on read_write), which InnoDB detects and rolls back by design.
2. **ColumnStore allows zero indexes.** `error 1069: Too many keys specified; max 0 keys allowed`, even
   for a PRIMARY KEY (`sysbench_columnstore_prepare_error.txt`). So it can't run an OLTP benchmark at all.
   It finds data by scanning column chunks and skipping chunks by their min/max values, not with B+ trees.
3. **ColumnStore is architecturally different.** It runs 6 processes of its own (PrimProc, WriteEngineServer,
   DMLProc, DDLProc, controllernode, workernode) beside the MariaDB server, reached through the handler API.
   Docker has no systemd, so we wrote a startup script that launches them first, with help from an AI
   assistant. MariaDB's official ColumnStore image hasn't been updated in about 3 years.
4. **MyRocks' read_write results vary between runs** (760 / 478 / 604 TPS), likely background compaction (LSM).

## Files
- `charts/`: 7 PNG charts, ready for the report and slides.
- `*_summary.csv`, `tpch_totals.csv`, `load.csv`, `index.csv`, `size_disk.csv`: the numbers behind
  every chart (usable as tables in the report).
- `findings/`: the raw error evidence for points 1 and 2.
