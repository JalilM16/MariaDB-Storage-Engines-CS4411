# Native Windows route (used for the report)

Docker Desktop could not start on the PC that ran these experiments (hardware virtualization is off in the
BIOS). So tasks 3 and 4 ran on MariaDB **11.8.10** from the official Windows zip, natively on Windows 11.
How to run the scripts, and how this route differs from Docker, is in [`../README.md`](../README.md).

The server binaries, the download and the data directory are **not** in the repository (several hundred MB;
see `.gitignore`). To recreate them, run the following in PowerShell, from this `native-win` folder:

1. Download `mariadb-11.8.10-winx64.zip` from https://mariadb.org/download/ (Windows, x86_64, ZIP file).
   We checked its SHA-256 (`05d04b46763ea3dc9111bfc82dc061e0a158c682a73d31ba34b13f2653c88d17`). Unzip it
   here, so that `mariadb-11.8.10-winx64\bin\mariadbd.exe` exists.
2. Create the data directory:
   ```powershell
   .\mariadb-11.8.10-winx64\bin\mariadb-install-db.exe --datadir="$PWD\data" --password=fin --port=3307
   ```
3. Add these lines to the `[mysqld]` section of the generated `data\my.ini`. They are the same settings as
   `../my.cnf`, plus the MyRocks plugin, which is a DLL in the Windows zip:
   ```ini
   plugin-load-add=ha_rocksdb.dll
   innodb_buffer_pool_size      = 1G
   aria_pagecache_buffer_size   = 512M
   loose-rocksdb_block_cache_size = 512M
   use_stat_tables              = PREFERABLY_FOR_QUERIES
   optimizer_use_condition_selectivity = 4
   histogram_type               = JSON_HB
   ```
4. Start the server with `start_server.ps1`. It replaces `docker compose up -d`, and the log goes to
   `data\mariadbd.err`. Check that `SHOW ENGINES` lists `ROCKSDB  YES`.

Files here:

- `scripts/`: copies of `../scripts/*.sh` with identical SQL. Only `common.sh` changed (Windows client over
  TCP, CRLF stripped). `04_tx_supplement.sh` is an extra script.
- `crash_test.ps1`: the crash test with `taskkill /F` instead of `docker kill` (see `../README.md`).
- `results_crash_run1_testB_invalid.txt`: the first crash run. Its Test B is invalid, because the statement
  finished before the crash.
- `rocksdb_stats_check.txt`: MyRocks statistics before and after a memtable flush, run after the experiments.

Stop the server with:
`.\mariadb-11.8.10-winx64\bin\mariadb-admin.exe --port=3307 --protocol=TCP -uroot -pfin shutdown`
