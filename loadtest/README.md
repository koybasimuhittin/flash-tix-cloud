# Load tests (Locust)

Locust runs on **one Spot e2-standard-2 VM in us-central1-a**, next to the cluster: never from a laptop, where ~150 ms of round trip and a home uplink would end up in every number. Master and worker processes share the VM (`--processes -1`), because the Free Trial's 8-vCPU cap leaves room for exactly one 2-vCPU VM next to 2 GKE nodes and data-vm.

## Run an experiment

```bash
make cloud-up                     # stack up, prints the URL
make loadtest-vm                  # Spot Locust VM (~$0.02/h), waits until Locust is installed
make loadtest exp=E1 label=run1 SHAPE=ramp STEP=50 STEP_S=60 USERS=800
make loadtest exp=E1 label=run2 SHAPE=ramp STEP=50 STEP_S=60 USERS=800   # every experiment twice
make cloud-down                   # also deletes the Locust VM
```

Each run writes `loadtest/results/<exp>/<timestamp>-<label>/`:

| File | Content |
|---|---|
| `locust_stats.csv`, `locust_stats_history.csv`, `locust_failures.csv`, `report.html` | Locust: latency percentiles, RPS and errors per endpoint; history every few seconds |
| `e2e_<pid>.csv` | one line per purchase: `epoch,ms,ok`, purchase response → ticket PDF downloadable (Pub/Sub → push → `ticket-pdf` → GCS → booking); kept out of Locust's stats so it doesn't skew the HTTP percentiles |
| `run.png` | `python3 loadtest/plot.py run <dir>`: users, throughput, p50/p95/p99, replicas + nodes, CPU per Deployment, ticket latency |
| `metrics.csv` | polled every 5 s from kubectl: HPA current/desired replicas and CPU %, CPU/memory per Deployment, node CPU, node count, pending pods |
| `monitoring.csv` | Cloud Monitoring for the run window: data-vm and Locust VM CPU, Pub/Sub backlog and oldest message age, DLQ sends, ticket-function instances. Fetched ~4.5 min after Locust stops, because Cloud Monitoring publishes VM CPU that late |
| `config.json` | everything needed to reproduce: git sha, knobs, app config (no secrets), HPA specs, resources and probes per Deployment, the ticket function's max instances, node pool, data-vm machine type |
| `oversell.txt` | `check_oversell --strict` after the run (must be clean) |

## What the users do

| User type | Weight | Flow | Load on |
|---|---|---|---|
| `BrowserUser` | 70 | event list (± city), event detail, seat availability | catalog (Redis cache), booking reads |
| `BuyerUser` | 25 | log in once; availability → hold 1–4 adjacent seats (retry other seats on 409, up to 3×) → purchase → poll the ticket PDF | Redis Lua holds, Postgres `UNIQUE(event, seat)`, Pub/Sub, Cloud Function |
| `RegistrantUser` | 5 | register + log in | auth (bcrypt, CPU) |

- Buyers log in with pre-created accounts (`seed_users.py`, `lt-00000@example.com`…, created once and kept in the database), so a buying test does not turn into a bcrypt storm.
- **Expected answers are not errors:** 409 (seat taken), 403 `SALES_NOT_OPEN` (before T0) and 429 (rate limit, the buyer backs off) count as successes. Everything else is a failure.
- **Ticket latency** (`e2e_*.csv`): from the purchase response until the PDF downloads. Over 60 s counts as a failure.
- Every run gets a **fresh event** (`prepare_event.py`), so every run starts with all seats free: 20 × 1000 seats, or 1 × 1000 for the flash sale.

## Load shapes (`SHAPE=`)

| Shape | Knobs (defaults) | Used for |
|---|---|---|
| `ramp` | `STEP=50` users every `STEP_S=60` s up to `USERS=600` | E1: capacity and first bottleneck |
| `steady` | `USERS=200` reached within `SPAWN_S=30`, held for `DURATION=600` s | E2 (HPA target), E4, E7 |
| `flash` | `IDLE_USERS=20` until T0 (`T0_IN=120` s after the run starts), then `USERS=1000` within `SPIKE_S=10`, held for `DURATION=600` s | E3, E6, demo |

The flash sale's T0 is an absolute time: the event is created with `sales_open_at = T0` and the shape spikes at the same moment.

## Experiments

Knobs are Terraform variables. `make experiment-config VARS='...'` applies them and redeploys, and `config.json` records what the cluster actually ran. Running it without `VARS` restores the baseline. `cloud-up` alone does **not** restore the cluster's app config.

| # | Question | Knob | Runs |
|---|---|---|---|
| E1 | Where is the capacity limit, and which tier is the first bottleneck? | — (baseline) | `SHAPE=ramp STEP=50 STEP_S=60 USERS=800` |
| E6 | How do Pub/Sub backlog and ticket latency react to the function's max instances? | `-var ticket_fn_max_instances=1` / `5` / `20` | `SHAPE=flash USERS=1000 DURATION=300` |
| E2 | Latency vs. pod-hours for the HPA CPU target | `-var hpa_cpu_target=50` / `70` / `90` | `SHAPE=steady USERS=150 DURATION=600` |
| E7 | Monolith vs. microservices under the same load | `-var monolith=true` (deploys `overlays/gke-monolith`) | `SHAPE=steady USERS=150 DURATION=600` |
| E3 | How long do errors last at the flash-sale moment, cold (1 node) vs. warm (2 nodes)? | `-var gke_min_nodes=2` + resize to 2 | `SHAPE=flash USERS=1000 DURATION=300` |
| E4 | What does the catalog cache save (DB CPU, p95)? | `-var catalog_cache_enabled=false` | `SHAPE=steady USERS=150 DURATION=600` |
| E8 | How many errors during scale-up without readiness probes? | `-var readiness_probes=false` (API pods lose startup + readiness probes) | `SHAPE=flash USERS=1000 DURATION=300` |

The monolith's CPU request is the sum of the three services' requests (1000m = 400m + 200m + 400m), with the same HPA target. Its HPA goes 1–6: a 1000m pod fits once per node.

## Rules

- At least **two runs per configuration**; nothing is changed by hand during a run.
- Experiment settings go through Terraform variables (`-var`), so `config.json` records them.
- A Spot preemption ruins a run: discard it and run it again.
