# Query-processing and transaction experiments (Report Sections 5 and 6)

**[FIN: add your scripts here, then fill in this file.]**

Suggested layout:

```
experiments/
  query_processing/   data generation (Sequence engine), Q1-Q4, EXPLAIN/ANALYZE and histogram runs, outputs
  transactions/       rollback, isolation, concurrent-write and crash-test scripts, outputs/logs
```

Setup used: MariaDB 11.8.10 from the official Windows zip, run natively on Windows 11
(1 GB InnoDB buffer pool, 512 MB Aria page cache, 512 MB RocksDB block cache, JSON_HB histograms).
Add the exact steps to rerun each experiment.
