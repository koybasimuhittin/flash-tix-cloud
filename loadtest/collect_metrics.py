"""Poll the cluster every few seconds during a run and append to metrics.csv (long format:
ts,kind,name,metric,value). Runs on the laptop next to kubectl, not on the Locust VM, and
only reads, so it does not disturb the run.

    python3 loadtest/collect_metrics.py <out.csv> [interval_s]     (stop with SIGTERM)
"""

import csv
import json
import re
import signal
import subprocess
import sys
import time

NS = "flashtix"
running = True


def kubectl(*args: str) -> str:
    result = subprocess.run(
        ["kubectl", *args], capture_output=True, text=True, timeout=20, check=False
    )
    return result.stdout


def deployment_of(pod: str) -> str:
    return re.sub(r"-[a-z0-9]{8,10}-[a-z0-9]{5}$", "", pod)


def quantity(value: str) -> float:
    """kubectl top units: 123m CPU → 123 (millicores), 45Mi → 45 (MiB). A node that has just
    joined reports <unknown>, which becomes NaN."""
    match = re.match(r"[\d.]+", value)
    if not match:
        return float("nan")
    number = float(match.group())
    if value.endswith("Gi"):
        return number * 1024
    if value.endswith("Ki"):
        return number / 1024
    if value.endswith("n"):
        return number / 1e6
    if value.endswith("m") or value.endswith("Mi"):
        return number
    return number * 1000  # whole cores


def sample(ts: float) -> list[tuple]:
    rows = []
    hpas = json.loads(kubectl("-n", NS, "get", "hpa", "-o", "json") or '{"items": []}')
    for hpa in hpas["items"]:
        name, st = hpa["metadata"]["name"], hpa.get("status", {})
        rows.append((ts, "hpa", name, "current_replicas", st.get("currentReplicas", 0)))
        rows.append((ts, "hpa", name, "desired_replicas", st.get("desiredReplicas", 0)))
        for metric in st.get("currentMetrics") or []:
            util = metric.get("resource", {}).get("current", {}).get("averageUtilization")
            if util is not None:
                rows.append((ts, "hpa", name, "cpu_utilization_pct", util))
    per_deploy: dict[str, list[float]] = {}
    for line in kubectl("-n", NS, "top", "pods", "--no-headers").splitlines():
        pod, cpu, mem = line.split()[:3]
        totals = per_deploy.setdefault(deployment_of(pod), [0.0, 0.0, 0])
        totals[0] += quantity(cpu)
        totals[1] += quantity(mem)
        totals[2] += 1
    for name, (cpu, mem, pods) in per_deploy.items():
        rows += [
            (ts, "deploy", name, "cpu_millicores", round(cpu)),
            (ts, "deploy", name, "memory_mib", round(mem)),
            (ts, "deploy", name, "running_pods", pods),
        ]
    for line in kubectl("top", "nodes", "--no-headers").splitlines():
        node, cpu, cpu_pct, mem = line.split()[:4]
        rows.append((ts, "node", node, "cpu_millicores", quantity(cpu)))
        pct = cpu_pct.rstrip("%")
        rows.append((ts, "node", node, "cpu_pct", pct if pct.isdigit() else "nan"))
    nodes = [n for n in kubectl("get", "nodes", "--no-headers").splitlines() if n.strip()]
    rows.append((ts, "cluster", "nodes", "count", len(nodes)))
    pending = kubectl(
        "-n", NS, "get", "pods", "--field-selector=status.phase=Pending", "-o", "name"
    )
    rows.append((ts, "cluster", "pods", "pending", len(pending.split())))
    return rows


def main() -> None:
    out, interval = sys.argv[1], float(sys.argv[2]) if len(sys.argv) > 2 else 5

    def stop(*_):
        global running
        running = False

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)
    with open(out, "a", newline="") as fh:
        writer = csv.writer(fh)
        if fh.tell() == 0:
            writer.writerow(["ts", "kind", "name", "metric", "value"])
        while running:
            start = time.time()
            try:
                writer.writerows(sample(round(start, 1)))
            except Exception as error:  # one bad sample must not end the series
                print(f"collect_metrics: {error!r}", file=sys.stderr)
            fh.flush()
            time.sleep(max(0.0, interval - (time.time() - start)))


if __name__ == "__main__":
    main()
