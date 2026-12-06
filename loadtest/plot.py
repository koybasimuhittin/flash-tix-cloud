"""Charts for the report from one or more run directories.

    python3 loadtest/plot.py run <run_dir>                 → <run_dir>/run.png
    python3 loadtest/plot.py compare <out.png> <metric> <label=run_dir>...
        metric: p95 | rps | failures | replicas:<hpa> | cpu:<deployment>

Small multiples on a shared time axis (seconds since the run started), one y-scale per
panel, a fixed categorical color order (never re-colored by rank), recessive grid.
"""

import csv
import json
import sys
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

# Validated categorical order (light surface), assigned in this order and never cycled.
SERIES = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]
TEXT, TEXT_2, GRID = "#191919", "#666666", "#e6e6e6"

plt.rcParams.update(
    {
        "font.size": 9,
        "axes.edgecolor": GRID,
        "axes.labelcolor": TEXT_2,
        "axes.titlesize": 10,
        "axes.titleweight": "bold",
        "axes.titlecolor": TEXT,
        "axes.titlelocation": "left",
        "axes.grid": True,
        "axes.axisbelow": True,
        "grid.color": GRID,
        "grid.linewidth": 0.8,
        "xtick.color": TEXT_2,
        "ytick.color": TEXT_2,
        "legend.frameon": False,
        "legend.fontsize": 8,
        "lines.linewidth": 2,
        "axes.spines.top": False,
        "axes.spines.right": False,
    }
)


def legend(ax, **kwargs) -> None:
    if ax.get_legend_handles_labels()[0]:
        ax.legend(**kwargs)


def locust_history(run: Path) -> tuple[list[float], dict[str, list[float]]]:
    """Aggregated rows of locust_stats_history.csv, keyed by column name; time is relative
    to the run start in config.json, the same origin as metrics.csv."""
    rows = [
        r
        for r in csv.DictReader(open(run / "locust_stats_history.csv"))
        if r["Name"] == "Aggregated"
    ]
    t0 = run_start(run)
    t = [float(r["Timestamp"]) - t0 for r in rows]

    def col(name: str) -> list[float]:
        return [float(r[name]) if r[name] not in ("", "N/A") else float("nan") for r in rows]

    return t, {
        "users": col("User Count"),
        "rps": col("Requests/s"),
        "failures": col("Failures/s"),
        "p50": col("50%"),
        "p95": col("95%"),
        "p99": col("99%"),
    }


def cluster_metrics(run: Path, t0: float) -> dict[tuple[str, str, str], tuple[list, list]]:
    """metrics.csv → {(kind, name, metric): (t, values)} with t relative to the run start."""
    series: dict[tuple[str, str, str], tuple[list, list]] = defaultdict(lambda: ([], []))
    path = run / "metrics.csv"
    if not path.exists():
        return series
    for r in csv.DictReader(open(path)):
        t, v = series[(r["kind"], r["name"], r["metric"])]
        t.append(float(r["ts"]) - t0)
        try:
            v.append(float(r["value"]))
        except ValueError:  # "<unknown>" from kubectl top for a node that has just joined
            v.append(float("nan"))
    return series


def run_start(run: Path) -> float:
    return float(json.load(open(run / "config.json"))["start_epoch"])


def e2e(run: Path) -> tuple[list[tuple[float, float]], list[tuple[float, float]]]:
    """Ticket latency samples from every worker's e2e_<pid>.csv, as (s since start, seconds):
    the delivered tickets, and the purchases whose ticket never came. Those carry the time
    Locust waited before it gave up (TICKET_TIMEOUT_S), so they sit on the timeout line."""
    t0, delivered, timed_out = run_start(run), [], []
    for path in run.glob("e2e_*.csv"):
        for line in path.read_text().splitlines():
            ts, ms, ok = line.split(",")
            (delivered if ok == "1" else timed_out).append((float(ts) - t0, float(ms) / 1000))
    return sorted(delivered), sorted(timed_out)


def plot_run(run: Path) -> Path:
    t, h = locust_history(run)
    metrics = cluster_metrics(run, run_start(run))
    fig, axes = plt.subplots(6, 1, figsize=(8, 13), sharex=True)

    axes[0].plot(t, h["users"], color=SERIES[0])
    axes[0].set_title("Concurrent users")

    axes[1].plot(t, h["rps"], color=SERIES[0], label="requests/s")
    axes[1].plot(t, h["failures"], color=SERIES[7], label="failures/s")
    axes[1].set_title("Throughput (req/s)")
    legend(axes[1], loc="upper left")

    for i, key in enumerate(("p50", "p95", "p99")):
        axes[2].plot(t, h[key], color=SERIES[i], label=key)
    axes[2].set_title("Response time, all requests (ms)")
    legend(axes[2], loc="upper left")

    hpas = sorted({name for kind, name, m in metrics if kind == "hpa"})
    for i, name in enumerate(hpas):
        mt, mv = metrics[("hpa", name, "current_replicas")]
        axes[3].step(mt, mv, where="post", color=SERIES[i], label=name)
    nt, nv = metrics.get(("cluster", "nodes", "count"), ([], []))
    if nt:
        axes[3].step(nt, nv, where="post", color=TEXT_2, linestyle="--", label="nodes")
    axes[3].set_title("Replicas per HPA, and nodes")
    legend(axes[3], loc="upper left", ncol=3)

    deploys = [d for d in hpas if ("deploy", d, "cpu_millicores") in metrics]
    for i, name in enumerate(deploys):
        mt, mv = metrics[("deploy", name, "cpu_millicores")]
        axes[4].plot(mt, mv, color=SERIES[i], label=name)
    axes[4].set_title("CPU per Deployment, all pods (millicores)")
    legend(axes[4], loc="upper left", ncol=3)
    delivered, timed_out = e2e(run)
    if delivered:
        axes[5].scatter(*zip(*delivered, strict=True), s=8, color=SERIES[0], linewidths=0)
    if timed_out:  # never drop them: a run where most tickets time out must not look fast
        axes[5].scatter(
            *zip(*timed_out, strict=True),
            s=14,
            marker="x",
            color=SERIES[7],
            label=f"no ticket within the timeout ({len(timed_out)} of "
            f"{len(delivered) + len(timed_out)} purchases)",
        )
        legend(axes[5], loc="upper left")
    axes[5].set_title("Purchase → ticket PDF ready (s), one dot per purchase")
    axes[5].set_xlabel("seconds since start")

    for ax in axes:
        ax.set_ylim(bottom=0)
    fig.suptitle(run.name, x=0.01, ha="left", color=TEXT_2, fontsize=9)
    fig.tight_layout()
    out = run / "run.png"
    fig.savefig(out, dpi=160)
    return out


def plot_compare(out: Path, metric: str, runs: list[tuple[str, Path]]) -> Path:
    fig, ax = plt.subplots(figsize=(8, 3.2))
    for i, (label, run) in enumerate(runs):
        if metric in ("p95", "rps", "failures"):
            t, h = locust_history(run)
            ax.plot(t, h[metric], color=SERIES[i], label=label)
        else:
            kind, name = metric.split(":")
            key = (
                ("hpa", name, "current_replicas")
                if kind == "replicas"
                else (
                    "deploy",
                    name,
                    "cpu_millicores",
                )
            )
            mt, mv = cluster_metrics(run, run_start(run))[key]
            ax.plot(mt, mv, color=SERIES[i], label=label)
    ax.set_title(metric)
    ax.set_xlabel("seconds since start")
    ax.set_ylim(bottom=0)
    ax.legend(loc="upper left")
    fig.tight_layout()
    fig.savefig(out, dpi=160)
    return out


def main() -> None:
    if sys.argv[1] == "run":
        print(plot_run(Path(sys.argv[2])))
    elif sys.argv[1] == "compare":
        runs = [(arg.split("=", 1)[0], Path(arg.split("=", 1)[1])) for arg in sys.argv[4:]]
        print(plot_compare(Path(sys.argv[2]), sys.argv[3], runs))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
