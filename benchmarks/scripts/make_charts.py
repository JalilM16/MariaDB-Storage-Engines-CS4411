"""Step 8b: draw the report/slide charts from the CSVs made by parse_results.py.

Run inside the tools container:   python /bench/scripts/make_charts.py
Reads:   /bench/results/*.csv
Writes:  /bench/charts/*.png

Design rules used:
- Each engine keeps ONE colour in every chart (colour follows the engine, never its rank).
- Colours were checked for colour-blind safety; three of them are low-contrast on white,
  so every bar carries a printed value label, and the CSVs are the table version.
- One y-axis per chart. Measures with very different scales get separate panels.
"""
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import matplotlib.ticker
import pandas as pd

RES = "/bench/results"
OUT = "/bench/charts"

COLOR = {"InnoDB": "#257de0", "MyRocks": "#f47230", "Aria": "#00b894", "ColumnStore": "#f2a600"}
INK, INK2, GRID, AXIS, SURFACE = "#191919", "#666666", "#e7e7e7", "#c2c2c2", "#ffffff"

plt.rcParams.update({
    "font.size": 10, "axes.edgecolor": AXIS, "axes.labelcolor": INK2, "axes.titlecolor": INK,
    "xtick.color": INK2, "ytick.color": INK2, "axes.spines.top": False, "axes.spines.right": False,
    "axes.grid": True, "axes.grid.axis": "y", "grid.color": GRID, "grid.linewidth": 0.8,
    "axes.axisbelow": True, "figure.facecolor": SURFACE, "axes.facecolor": SURFACE,
    "savefig.dpi": 200, "savefig.bbox": "tight",
})


def fmt(v):
    return f"{v:,.0f}" if v >= 100 else (f"{v:,.1f}" if v >= 10 else f"{v:,.2f}")


def bars(ax, names, values, unit=""):
    """One bar per engine, coloured by engine, value label above each bar."""
    x = range(len(names))
    ax.bar(x, values, color=[COLOR[n] for n in names], width=0.6,
           edgecolor=SURFACE, linewidth=2)
    ax.set_xticks(list(x), names)
    top = max(values)
    for i, v in enumerate(values):
        ax.text(i, v + top * 0.02, fmt(v) + unit, ha="center", va="bottom", color=INK, fontsize=9)
    ax.set_ylim(0, top * 1.15)


def title(fig, main, sub):
    """Title + subtitle in a reserved band at the top, so they never overlap each other or the plot."""
    h = fig.get_figheight()
    fig.text(0.01, 1 - 0.12 / h, main, ha="left", va="top", fontsize=13, color=INK, fontweight="bold")
    fig.text(0.01, 1 - 0.42 / h, sub, ha="left", va="top", fontsize=9.5, color=INK2)
    fig.tight_layout(rect=[0, 0, 1, 1 - 0.75 / h])


def save(fig, name):
    fig.savefig(f"{OUT}/{name}")
    plt.close(fig)
    print("wrote charts/" + name)


# ---------- sysbench (H1) ----------
sb = pd.read_csv(f"{RES}/sysbench_summary.csv").dropna(subset=["tps"])
TESTS = ["point_select", "read_write", "write_only"]
ROW_ENGINES = ["InnoDB", "MyRocks", "Aria"]

for metric, unit, main, sub in [
    ("tps", "", "OLTP throughput (sysbench), higher is better",
     "Transactions per second, median of 3 runs, 8 threads, 60 s. ColumnStore could not run: it allows no indexes."),
    ("p95_ms", " ms", "OLTP latency (sysbench), lower is better",
     "95th-percentile latency per transaction in ms, median of 3 runs. ColumnStore could not run: it allows no indexes."),
]:
    fig, axes = plt.subplots(1, 3, figsize=(11, 3.6))
    for ax, test in zip(axes, TESTS):
        d = sb[sb.test == test].set_index("engine").reindex(ROW_ENGINES)
        bars(ax, ROW_ENGINES, d[metric].tolist(), unit)
        ax.set_title(test, fontsize=10.5, loc="left")
    axes[0].set_ylabel("transactions / s" if metric == "tps" else "ms")
    title(fig, main, sub)
    save(fig, f"sysbench_{metric}.png")

# ---------- TPC-H (H3) ----------
tq = pd.read_csv(f"{RES}/tpch_summary.csv")
TPCH_ENGINES = ["InnoDB", "MyRocks", "ColumnStore"]

tot = pd.read_csv(f"{RES}/tpch_totals.csv").set_index("engine").reindex(TPCH_ENGINES)
fig, ax = plt.subplots(figsize=(6, 3.6))
bars(ax, TPCH_ENGINES, (tot["total_ms_22_queries"] / 1000).tolist(), " s")
ax.set_ylabel("seconds")
title(fig, "TPC-H: total time for all 22 queries, lower is better",
      "Sum of each query's median over 3 runs, scale factor 1 (about 1 GB).")
save(fig, "tpch_total.png")

fig, ax = plt.subplots(figsize=(13, 4.2))
w = 0.27
for k, eng in enumerate(TPCH_ENGINES):
    d = tq[tq.engine == eng].set_index("query").reindex(range(1, 23))
    ax.bar([q + (k - 1) * w for q in range(1, 23)], d["median_ms"] / 1000, width=w,
           color=COLOR[eng], edgecolor=SURFACE, linewidth=1, label=eng)
ax.set_yscale("log")
ax.yaxis.set_major_formatter(matplotlib.ticker.FuncFormatter(lambda v, _: f"{v:g} s"))
ax.set_xticks(range(1, 23), [f"Q{q}" for q in range(1, 23)])
ax.set_ylabel("seconds (log scale)")
ax.legend(frameon=False, ncol=3, loc="upper left", bbox_to_anchor=(0, 1.0))
ax.set_xlim(0.4, 22.6)
title(fig, "TPC-H: time per query, lower is better",
      "Median of 3 runs. Log scale: each grid step is 10x. ColumnStore is fastest on 16 of 22 queries.")
save(fig, "tpch_per_query.png")

# ---------- load time ----------
ld = pd.read_csv(f"{RES}/load.csv").groupby("engine")["ms"].sum().reindex(TPCH_ENGINES)
fig, ax = plt.subplots(figsize=(6, 3.6))
bars(ax, TPCH_ENGINES, (ld / 1000).tolist(), " s")
ax.set_ylabel("seconds")
title(fig, "TPC-H load time, lower is better",
      "LOAD DATA for all 8 tables (6.0 M lineitem rows), before any indexes were built.")
save(fig, "load_time.png")

# ---------- index build time ----------
ix = pd.read_csv(f"{RES}/index.csv").groupby("engine")["ms"].sum().reindex(["InnoDB", "MyRocks"])
fig, ax = plt.subplots(figsize=(6, 3.6))
bars(ax, ["InnoDB", "MyRocks"], (ix / 1000).tolist(), " s")
ax.set_ylabel("seconds")
title(fig, "Index build time, lower is better",
      "8 primary keys + 8 secondary indexes on TPC-H. ColumnStore: n/a (allows no indexes).")
save(fig, "index_build_time.png")

# ---------- disk size (H2) ----------
ds = pd.read_csv(f"{RES}/size_disk.csv").set_index("engine").reindex(TPCH_ENGINES)
fig, ax = plt.subplots(figsize=(6, 3.6))
bars(ax, TPCH_ENGINES, ds["disk_mb"].tolist(), " MB")
ax.set_ylabel("MB on disk")
title(fig, "TPC-H on-disk size, lower is better",
      "Data + indexes, measured with du. MyRocks measured after restart + compaction.")
save(fig, "disk_size.png")

print("done: charts are in benchmarks\\charts\\")
