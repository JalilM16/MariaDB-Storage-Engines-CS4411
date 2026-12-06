# Query-processing and transaction experiments (Report Sections 5 and 6)

Everything is in [`query_and_transactions/`](query_and_transactions/). Its README explains what each
experiment tests, how to rerun it, and which results file feeds which report section.

Both tasks are kept in one folder, not split into `query_processing/` and `transactions/`, because they share
one server setup, one helper file (`scripts/common.sh`) and the native-Windows route:

```
experiments/query_and_transactions/
  scripts/01_setup_data.sh          Section 5: dataset (Sequence engine), one database per engine
  scripts/02_query_experiments.sh   Section 5: engine statistics, Q1-Q4 EXPLAIN/ANALYZE, histograms
  scripts/03_tx_experiments.sh      Section 6: rollback, isolation levels, concurrent writes, lost updates
  crash_test.ps1                    Section 6: simulated crash (Docker route)
  native-win/                       the route actually used: same SQL, Windows client, crash test via taskkill
  results/                          outputs used in the report
```

Setup used: MariaDB 11.8.10 from the official Windows zip, run natively on Windows 11, because Docker could
not start on that PC without BIOS virtualization (1 GB InnoDB buffer pool, 512 MB Aria page cache, 512 MB
RocksDB block cache, `JSON_HB` histograms). The Docker setup (MariaDB 11.8 + `mariadb-plugin-rocksdb`) is
included as well.
