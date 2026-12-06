"""Step 8a: turn the raw benchmark text files into CSV tables.

Run inside the tools container:   python /bench/scripts/parse_results.py
Reads:   /bench/results/raw/*.txt
Writes:  /bench/results/*.csv   (all runs + a median-of-3 summary for each benchmark)
"""
import glob, os, re
import pandas as pd

RAW = "/bench/results/raw"
OUT = "/bench/results"

# sysbench calls MyRocks "rocksdb"; use the engine names from the proposal everywhere
ENGINE_NAME = {"innodb": "InnoDB", "aria": "Aria", "rocksdb": "MyRocks", "myrocks": "MyRocks",
               "columnstore": "ColumnStore"}


def sysbench():
    rows = []
    for path in glob.glob(f"{RAW}/sysbench_*_run*.txt"):
        m = re.match(r"sysbench_(innodb|aria|rocksdb|columnstore)_(oltp_[a-z_]+)_run(\d)\.txt",
                     os.path.basename(path))
        if not m:
            continue
        text = open(path).read()
        tps = re.search(r"transactions:\s+\d+\s+\(([\d.]+) per sec", text)
        p95 = re.search(r"95th percentile:\s+([\d.]+)", text)
        ign = re.search(r"ignored errors:\s+(\d+)", text)
        rows.append({"engine": ENGINE_NAME[m[1]], "test": m[2].replace("oltp_", ""), "run": int(m[3]),
                     "tps": float(tps[1]) if tps else None,
                     "p95_ms": float(p95[1]) if p95 else None,
                     "ignored_errors": int(ign[1]) if ign else None})
    df = pd.DataFrame(rows).sort_values(["engine", "test", "run"])
    df.to_csv(f"{OUT}/sysbench_runs.csv", index=False)

    summary = df.groupby(["engine", "test"], as_index=False)[["tps", "p95_ms", "ignored_errors"]].median()
    summary["note"] = ""
    # ColumnStore could not run sysbench at all (see results/findings)
    for test in ["point_select", "read_write", "write_only"]:
        summary.loc[len(summary)] = {"engine": "ColumnStore", "test": test, "tps": None, "p95_ms": None,
                                     "ignored_errors": None,
                                     "note": "not supported: error 1069, ColumnStore allows 0 keys"}
    summary.to_csv(f"{OUT}/sysbench_summary.csv", index=False)
    print(f"sysbench: {len(df)} runs -> sysbench_runs.csv, sysbench_summary.csv")


def tpch():
    rows = []
    for path in glob.glob(f"{RAW}/tpch_*.txt"):
        engine = ENGINE_NAME[os.path.basename(path)[5:-4]]
        for line in open(path):
            m = re.match(r"run(\d) q(\d+) (\d+) ms (\S+)", line)
            if m:
                rows.append({"engine": engine, "run": int(m[1]), "query": int(m[2]),
                             "ms": int(m[3]), "status": m[4]})
    df = pd.DataFrame(rows).sort_values(["engine", "query", "run"])
    df.to_csv(f"{OUT}/tpch_runs.csv", index=False)

    summary = df.groupby(["engine", "query"], as_index=False).agg(
        median_ms=("ms", "median"), all_ok=("status", lambda s: (s == "OK").all()))
    summary.to_csv(f"{OUT}/tpch_summary.csv", index=False)
    totals = summary.groupby("engine", as_index=False)["median_ms"].sum().rename(
        columns={"median_ms": "total_ms_22_queries"})
    totals.to_csv(f"{OUT}/tpch_totals.csv", index=False)
    print(f"tpch: {len(df)} query runs -> tpch_runs.csv, tpch_summary.csv, tpch_totals.csv")


def load_and_index():
    rows = []
    for path in glob.glob(f"{RAW}/load_*.txt"):
        engine = ENGINE_NAME[os.path.basename(path)[5:-4]]
        for line in open(path):
            m = re.match(r"(\w+) (\d+) ms", line)
            if m:
                rows.append({"engine": engine, "table": m[1], "ms": int(m[2])})
    pd.DataFrame(rows).to_csv(f"{OUT}/load.csv", index=False)

    rows = []
    for path in glob.glob(f"{RAW}/index_*.txt"):
        engine = ENGINE_NAME[os.path.basename(path)[6:-4]]
        for line in open(path):
            m = re.match(r"(\d+) ms\s+(.+?);?\s*$", line)
            if m:
                rows.append({"engine": engine, "statement": m[2], "ms": int(m[1])})
    pd.DataFrame(rows).to_csv(f"{OUT}/index.csv", index=False)
    print("load + index -> load.csv, index.csv")


def size():
    tables, disk = [], []
    for path in glob.glob(f"{RAW}/size_*.txt"):
        engine = ENGINE_NAME[os.path.basename(path)[5:-4]]
        du = {}
        for line in open(path):
            parts = line.split()
            if len(parts) == 5 and parts[0] != "table_name":
                tables.append({"engine": engine, "table": parts[0], "data_mb": float(parts[2]),
                               "index_mb": float(parts[3]), "total_mb": float(parts[4])})
            m = re.match(r"(du_mb\w*)\s+(\d+)", line)
            if m:
                du[m[1]] = int(m[2])
        # MyRocks: use the settled size (after restart + compaction); the first du included WAL logs
        settled = du.get("du_mb_after_compaction", du.get("du_mb"))
        disk.append({"engine": engine, "disk_mb": settled,
                     "first_measurement_mb": du.get("du_mb"),
                     "reported_by_information_schema_mb": None})
    tdf = pd.DataFrame(tables)
    tdf.to_csv(f"{OUT}/size_tables.csv", index=False)
    ddf = pd.DataFrame(disk)
    ddf["reported_by_information_schema_mb"] = ddf["engine"].map(tdf.groupby("engine")["total_mb"].sum())
    ddf.to_csv(f"{OUT}/size_disk.csv", index=False)
    print("size -> size_tables.csv, size_disk.csv")


if __name__ == "__main__":
    sysbench()
    tpch()
    load_and_index()
    size()
    print("done: CSVs are in benchmarks\\results\\")
