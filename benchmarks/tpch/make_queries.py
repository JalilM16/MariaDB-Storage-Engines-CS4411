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
