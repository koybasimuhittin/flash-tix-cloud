# Running the experiments: guide for the teammate

From 2026-12-06 the experiments (step 10) are run by the teammate. Everything else exists and is tested: infrastructure, deploy, load-test harness, charts. This page goes from "no access yet" to "results committed". Background: [`HANDOFF.md`](HANDOFF.md) (state, rules, gotchas) and [`../loadtest/README.md`](../loadtest/README.md) (how the harness works).

**State on 2026-12-07: every experiment has run.** The results are in `loadtest/results/` (#33, #40, #41, #44) and summarized in [section 5](#5-results). The commands below are what was run, so any experiment can be repeated.

**Only one person drives the cloud at a time.** The Terraform state and the stack are shared. If two people run `cloud-up`/`cloud-down` or `experiment-config` at once, Terraform's state lock stops one of them, and the stack ends up in a state neither expects. From now on, the teammate drives the cloud.

## 1. Access (once)

| What | Who does it | How |
|---|---|---|
| GCP project `flashtix-cmpe48a`: **Owner** | project owner, in the browser | Console → IAM & Admin → IAM → Grant access → teammate's Google account → role *Owner*. The teammate accepts the e-mail invitation. (A project without an organization accepts new owners only through this invitation.) |
| Billing account: **Billing Account Costs Manager** | project owner | `gcloud billing accounts add-iam-policy-binding 0155A0-4B3348-B7D707 --member user:<email> --role roles/billing.costsManager`. Terraform reads the budget alert, and the teammate can see the spend. |
| GitHub `koybasimuhittin/flash-tix-cloud`: write | project owner | `gh api -X PUT repos/koybasimuhittin/flash-tix-cloud/collaborators/<github-user> -f permission=push`; the teammate accepts the invite |
| GitHub `koybasimuhittin/flash-tix-course` (private: plan, status, report material) | project owner | same, for that repo |

## 2. Laptop setup (once)

macOS (Homebrew). On Linux, use the same tools from their own installers.

```bash
brew install --cask gcloud-cli
brew install hashicorp/tap/terraform
gcloud components install kubectl gke-gcloud-auth-plugin
echo 'export PATH="/opt/homebrew/share/google-cloud-sdk/bin:$PATH"' >> ~/.zshrc && exec zsh
gcloud auth login                         # the account that got Owner
gcloud config set project flashtix-cmpe48a

git clone https://github.com/koybasimuhittin/flash-tix-cloud.git && cd flash-tix-cloud
printf 'project_id      = "flashtix-cmpe48a"\nbilling_account = "0155A0-4B3348-B7D707"\n' > infra/terraform/terraform.tfvars
make tf-init                              # shared state in gs://flashtix-cmpe48a-tfstate
make kube-credentials                     # kubectl → the cluster (its control plane runs even while the stack is down)
python3 -m venv .venv && .venv/bin/pip install -q matplotlib   # charts only
```

No Docker is needed: the images are already in Artifact Registry, and `make deploy` keeps the running tag.

## 3. Every session

```bash
make cloud-up            # ~4 min. Starts data-vm + 1 node + load balancer; renders the local config
make loadtest-vm         # ~2 min. Spot Locust VM (~$0.02/h); first SSH creates your IAP/OS Login key
# ... runs (section 4) ...
make cloud-down          # ~3 min. Ends with cloud-status: expect data-vm TERMINATED and no forwarding rules
```

- **Never leave the stack up.** It costs ≈ $0.18/h idle and up to ≈ $0.55/h while a run holds all 6 nodes (estimates from list prices). A forgotten night costs ≈ $2–3. The account is no longer a Free Trial: spend beyond the credit goes to the card.
- **Sizing changed on 2026-12-06** (after E1's two runs): up to 6 nodes instead of 2, larger CPU requests, HPA maximums 8 / 8 / 6 (auth / booking / catalog), data-vm e2-standard-2. See `docs/cloud-runbook.md` §2. Results measured before and after that change must not be compared with each other.
- After each session, note the date, hours and configuration (for the report's cost section). Billing → Reports shows the spend the next day.
- `cloud-up`/`cloud-down` and `loadtest-vm` run a non-interactive `terraform apply`. Don't run plain `make tf-apply` (it asks interactively and would bring the stack up).

## 4. The runs

Each `make loadtest` creates a fresh event and waits until every HPA is back at its minimum replicas. Then it runs Locust on the VM with no manual steps and copies everything to `loadtest/results/<exp>/<timestamp>-<label>/`. A run takes its shape's duration plus ~2 min, and then waits until Cloud Monitoring has the run's last minutes (up to 4.5 min after Locust stops; the next run would wait that long for the HPAs anyway). **Run every configuration twice.** Don't touch the cluster during a run.

**E1 (capacity): done on 2026-12-06**, first on 2 nodes (`run1`, `run2`), then again on 6 nodes after the 16-vCPU sizing (`n6-run1`, `n6-run2`), all in `loadtest/results/E1/`. The 6-node result is in [section 5](#5-results). Findings of the 2-node runs:
- **The knee is at ≈ 200 users (≈ 100 req/s).** Up to 200 users p95 stays at 0.1–0.8 s with 0 failures. From 250 users on, throughput *falls* and p95 climbs to 4–35 s. Failures (504/502 from the gateway) start at 350–450 users.
- **First bottleneck: booking-service CPU, then the cluster's CPU ceiling.**
  - auth and booking reach their max of 4 replicas within ~2 min, and the Cluster Autoscaler is at its max of 2 nodes (the trial's 8-vCPU cap), so nothing more can scale.
  - booking uses ≈ 2 cores and auth (bcrypt) ≈ 1.5–2.5 cores of the ≈ 3.8 the nodes can give.
  - Almost all failures are `GET /api/booking/events/{id}/availability`. Its answer lists every sold and held seat, so it grows as the 20,000-seat event sells.
- **Not the bottleneck:** data-vm CPU ≤ 19 % (Postgres + Redis), the Locust VM ≤ 11 %, and Pub/Sub (backlog ≤ 7 messages).
- **Found afterwards: part of what these runs show above the knee is self-inflicted.**
  - The kubelet restarted booking containers for failed liveness probes: 22 times in run 1, 20 in run 2 (Cloud Logging, Kubernetes events). Readiness and liveness failures start at ≈ 200 users (3–4 min into each run), the restarts at 350–400 users.
  - booking also answered 500 (817 in run 1, 1,173 in run 2, `locust_failures.csv`): mostly the Redis client pool refusing a connection at once when 100 were in use (booking logs, run 2).
  - Both are fixed after these runs (#35: longer liveness timeout, a waiting Redis pool). The 6-node reruns (`n6-*`) were made with these fixes.
- **Steady-load users.** The plan was `USERS=150`, below the 2-node knee. On 6 nodes E2, E4 and E7 ran at **200 users**. At 200, booking sat at its cap of 8 pods for every HPA target, so E2 was repeated at **100 users** (`u100-*`); E2's comparison uses those runs.

**E6: ticket-function max instances**, flash-sale shape (1000 seats sell out within seconds, so a burst of tickets):

```bash
for n in 1 5 20; do
  make experiment-config VARS="-var ticket_fn_max_instances=$n"
  make loadtest exp=E6 label=max$n-run1 SHAPE=flash USERS=1000 DURATION=300
  make loadtest exp=E6 label=max$n-run2 SHAPE=flash USERS=1000 DURATION=300
done
```

Look at: ticket latency (`e2e_*.csv`, bottom panel of `run.png`), plus `pubsub_backlog`, `pubsub_oldest_age_s` and `ticket_fn_instances` in `monitoring.csv`.

**E2: HPA CPU target** (run at 200 users, then repeated at 100):

```bash
for t in 50 70 90; do
  make experiment-config VARS="-var hpa_cpu_target=$t"
  make loadtest exp=E2 label=t$t-run1 SHAPE=steady USERS=200 DURATION=600
  make loadtest exp=E2 label=t$t-run2 SHAPE=steady USERS=200 DURATION=600
  make loadtest exp=E2 label=u100-t$t-run1 SHAPE=steady USERS=100 DURATION=600
  make loadtest exp=E2 label=u100-t$t-run2 SHAPE=steady USERS=100 DURATION=600
done
```

Look at: p95 vs. pod-count over time. Pod-seconds come from `metrics.csv` (`hpa,*,current_replicas` × 5 s); they stand for cost.

**E7: monolith vs. microservices** (200 users). The baseline microservices runs at 70 % are E2's `t70` runs at 200 users.

```bash
make experiment-config VARS="-var monolith=true"     # deploys overlays/gke-monolith
make loadtest exp=E7 label=monolith-run1 SHAPE=steady USERS=200 DURATION=600
make loadtest exp=E7 label=monolith-run2 SHAPE=steady USERS=200 DURATION=600
make experiment-config                                # back to the baseline (microservices, 70 %, max 5)
```

`monolith-run1` failed at login 5 s after the deploy and was discarded; `monolith-run2` and `monolith-run3` are the two runs.

Look at: total CPU (`deploy,*,cpu_millicores`), p95 overall and per endpoint, and how fast replicas rise. Don't compare pod counts: a monolith pod requests 1000m of CPU, the microservice pods 50–400m.

**E3: cold vs. warm start at the flash-sale moment** (same flash parameters as E6, so E6's `max5` runs double as extra data):

```bash
# cold: 1 node at T0. After earlier runs the autoscaler needs ~10 min to drop the second node.
until [ "$(kubectl get nodes --no-headers | wc -l | tr -d ' ')" -eq 1 ]; do sleep 30; done
make loadtest exp=E3 label=cold-run1 SHAPE=flash USERS=1000 DURATION=300
until [ "$(kubectl get nodes --no-headers | wc -l | tr -d ' ')" -eq 1 ]; do sleep 30; done
make loadtest exp=E3 label=cold-run2 SHAPE=flash USERS=1000 DURATION=300
# warm: 2 nodes already there at T0
make experiment-config VARS="-var gke_min_nodes=2"
gcloud container clusters resize flashtix --node-pool main --zone us-central1-a --num-nodes 2 --quiet
make loadtest exp=E3 label=warm-run1 SHAPE=flash USERS=1000 DURATION=300
make loadtest exp=E3 label=warm-run2 SHAPE=flash USERS=1000 DURATION=300
make experiment-config                                # back to min 1 node
```

Look at: failures and p95 in the first ~2 min after T0, and `cluster,pods,pending` and `cluster,nodes,count` in `metrics.csv`. How long do new pods wait for a node? Check `start_nodes` in each run's `config.json` (cold must be 1, warm 2).

In the first round only `cold-run1` started where it should: `cold-run2` started on 2 nodes because the node pool had not shrunk yet, `warm-run2` on 6, and `warm-run1` ran without the pool pinned. The second round (#44: `cold-run3`, `warm-run3`, `warm-run4`) pinned the node count instead of waiting for the autoscaler: after the HPAs were back at their minimum, resize the node pool to exactly 1 (cold) or 2 (warm, with `gke_min_nodes=2`), and start the run only when no pod is Pending.

**E4: catalog cache** (200 users; the cache-on runs are E2's `t70` runs at 200 users):

```bash
make experiment-config VARS="-var catalog_cache_enabled=false"
make loadtest exp=E4 label=nocache-run1 SHAPE=steady USERS=200 DURATION=600
make loadtest exp=E4 label=nocache-run2 SHAPE=steady USERS=200 DURATION=600
make experiment-config
```

Look at: p95 of `/api/events?city` and `/api/events/{id}` (`locust_stats.csv`), catalog CPU and replicas (`metrics.csv`), and data-vm CPU (`monitoring.csv`, `data_vm_cpu`). With the cache off, every catalog read goes to Postgres.

**E8: readiness probes** (flash parameters as E6; the probes-on runs are E6's `max5` runs):

```bash
make experiment-config VARS="-var readiness_probes=false"   # API pods lose startup + readiness probes
make loadtest exp=E8 label=noprobes-run1 SHAPE=flash USERS=1000 DURATION=300
make loadtest exp=E8 label=noprobes-run2 SHAPE=flash USERS=1000 DURATION=300
make experiment-config                                       # probes back on
```

Look at: failures/s while the HPAs add pods (`run.png`, `locust_failures.csv`: 502s and connection errors). Without probes, a new pod gets traffic as soon as its container starts, before it can serve. Liveness probes stay on in both cases.

**Always end with `make experiment-config` (no VARS)**, so the next session starts from the baseline. Then run `make cloud-down`.

**How long it takes.** One run = its shape + ~2 min of setup and copying + ~5–6 min waiting for the HPAs to scale back down (scale-down waits 300 s after the load stops):

| Shape | One run, including the wait |
|---|---|
| ramp (E1) | ~24 min |
| flash (E6, E3, E8) | ~15 min |
| steady (E2, E4, E7) | ~18 min |

Each `make experiment-config` adds ~3 min, and each session ~10 min to start and stop.
- **Must-haves:** E6 ≈ 1 h 40 min, E2 ≈ 2 h, E7 ≈ 45 min, so **≈ 4.5 h** in total.
- **Optional:** E3 ≈ 1.5 h, E4 ≈ 45 min, E8 ≈ 35 min, so **≈ 3 h** in total.
- **Together:** ≈ 7.5 h of cloud time ≈ $2.3. Split it into 2–3 sessions and do the must-haves first. The runs need no attention while they go.
- **Tip:** make E3's cold runs the **first run of a session**. Right after `cloud-up` the cluster has exactly 1 node, so there is no ~10 min wait for the second node to go away.

## 5. Results

The runs started between 2026-12-06 14:28 and 2026-12-07 12:14 (Istanbul time, from the folder names); E1 `run1`/`run2` on 2 nodes, everything else on the 16-vCPU sizing (up to 6 nodes). Figures are computed from each run's files. p95 is the whole-run value from the `Aggregated` row of `locust_stats.csv`, unless a step or an endpoint is named. Pod-seconds are the sum of `hpa,*,current_replicas` over time in `metrics.csv`. Lines marked *reading* are interpretation, not measurement. Every run's `oversell.txt` says no seat was sold twice.

| Exp. | Runs | Result | Source |
|---|---|---|---|
| E1, 2 nodes | `run1`, `run2` | knee ≈ 200 users (≈ 100 req/s); first bottleneck booking CPU, then the 2-node cap | section 4 above |
| E1, 6 nodes | `n6-run1`, `n6-run2` | p95 under 1 s up to 300 and 400 users (≈ 145 and ≈ 190 req/s). auth and booking reach 8 replicas, the nodes reach 100 % CPU; data-vm CPU ≤ 27 % | median p95 per user step from `locust_stats_history.csv`; `metrics.csv`; `monitoring.csv` |
| E6 | `max1-run2`/`run3`, `max5-run1`/`run2`, `max20-run1`/`run3` | purchase-to-ticket median: max 1 → 8.7 / 12.2 s, max 5 → 1.4 / 1.5 s, max 20 → 1.4 / 1.9 s. p95: 33 s / over 60 s, 3.5 / 6.3 s, 8.1 / 8.6 s. In `max1-run3` 56 of 386 tickets were not ready within Locust's 60 s wait | `e2e_*.csv` |
| E2, 100 users | `u100-t50/t70/t90-run1/run2` | pod-seconds: 50 % → 7,756 / 6,878, 70 % → 5,142 / 5,130, 90 % → 4,175 / 3,956. p95: 0.16 / 0.14 s, 0.15 / 0.16 s, 0.24 / 0.22 s. booking max pods 7–8, 6, 4–5 | `locust_stats.csv`, `metrics.csv` |
| E2, 200 users | `t50/t70/t90-run1/run2` | booking at its cap of 8 pods for every target. Pod-seconds 11,118 / 10,684, 9,149 / 9,125, 7,969 / 7,564; p95 0.64–0.90 s with no order by target | `locust_stats.csv`, `metrics.csv` |
| E7 | `monolith-run2`/`run3` vs. E2 `t70` at 200 | p95: monolith 0.54 / 0.46 s, microservices 0.62 / 0.82 s. CPU used (avg): 3.3 vs. 3.9 cores. p95 of `/api/events?city`: 330 / 260 ms vs. 37 / 45 ms. CPU requested over time: ≈ 2,900 vs. ≈ 3,100 core-seconds | `locust_stats.csv`; `metrics.csv` (`deploy,*,cpu_millicores`; replicas × the requests in `config.json`) |
| E4 | `nocache-run1`/`run2` vs. E2 `t70` at 200 | p95 of `/api/events?city`: 84 / 89 ms (cache on: 37 / 45 ms). catalog CPU avg 228m, up to 3 pods (on: ≈ 100m, 1 pod). data-vm CPU avg 38 / 41 % (on: 16 / 17 %). p95 overall 0.87 / 1.4 s; 0 and 55 failures | `locust_stats.csv`, `metrics.csv`, `monitoring.csv` (`data_vm_cpu`) |
| E3 | `cold-run1`/`run3` (1 node at T0), `warm-run3`/`run4` (2 nodes) | failures in the first 120 s after T0: 13.5 % / 17.5 % on 1 node, 0.8 % / 0.9 % on 2. 3 nodes reached after 154 / 139 s and 97 / 115 s. Ticket median 5.3 / 6.2 s vs. 4.0 / 4.2 s. Starting on 1 node, most failures are 504s from the gateway (3,330 and 5,900) | `locust_stats_history.csv`, `metrics.csv` (`cluster,nodes,count`), `e2e_*.csv`, `locust_failures.csv` |
| E8 | `noprobes-run1`/`run2` vs. E6 `max5` | 502 responses: 999 / 457 without probes, 130 / 22 with them. Failure rate 1.43 / 0.74 % vs. 1.77 / 0.24 % | `locust_failures.csv`, `locust_stats.csv` |

*Readings:*
- **E2:** 70 % is the balance point. 50 % costs about 42 % more pod-seconds than 70 % with no better p95. 90 % saves about 21 % and its p95 is about 50 % higher.
- **E7:** at this scale the monolith is slightly faster overall and uses ≈ 15 % less CPU. The light catalog reads are 6–9 times slower in it, because they share a process with bcrypt and purchases.
- **E4:** without the cache, catalog reads go to Postgres: the event list is about twice as slow and data-vm CPU rises 2.4 times, but data-vm is still not the bottleneck.
- **E3:** a second node that is ready at T0 cuts the failures of the first two minutes 15–22 times. The third node takes 97–154 s either way; what differs is whether two nodes can carry the load meanwhile. The cost is one extra e2-standard-2 node for the minutes before the sale.
- **E8:** removing the probes shows up in the 502 count, not in the total failure rate. All four runs started on 6 nodes, so most pods were ready before the load; a cold start was not tested.

Runs kept in the folders but left out of the comparisons:
- E6 `max1-run1` and `max20-run2` started on 1 node (`start_nodes` in `config.json`).
- E6 `max20-run1`: `end_epoch` in `config.json` is about two hours after `start_epoch`, but its request count is in line with the other 300 s runs.
- E3 `cold-run2`, `warm-run1` and `warm-run2` (first round): the node count at T0 was not pinned, see the E3 section above.
- E3 `cold-run1`: `check_oversell.py` stopped on a connection reset during its second check; the first check (no seat sold twice) passed.

## 6. Charts and committing results
.venv/bin/python loadtest/plot.py run loadtest/results/E6/<run-dir>          # → <run-dir>/run.png
.venv/bin/python loadtest/plot.py compare report-e6-p95.png p95 max1=<dir> max5=<dir> max20=<dir>
#   metric: p95 | rps | failures | replicas:<hpa> | cpu:<deployment>
```

Commit the results with a PR: branch → `git add loadtest/results/<exp>` → commit → PR with `Closes #N` → merge when CI is green. **Never commit** `.env*`, `infra/terraform/terraform.tfvars`, Terraform state or `infra/k8s/overlays/*/generated/`. Those files are gitignored; still check `git status` before every commit.

## 7. When something goes wrong

| Symptom | Fix |
|---|---|
| `make loadtest` → "no load balancer IP" | run `make cloud-up` first |
| a run's `oversell.txt` is not clean | **stop and report it**: a seat was sold twice (has never happened) |
| failures right at the start of a run after `cloud-up` | cold pods. The first run of a session can be a throw-away warm-up (`exp=warmup`, delete the folder) |
| the Spot Locust VM was preempted (run ends early, `locust.log` cut off) | delete that run's folder, `make loadtest-vm`, and repeat the run. `loadtest-vm` re-applies the knobs of your last `make experiment-config`; check `ticket_fn` in the next run's `config.json` |
| Terraform "Error acquiring the state lock" | someone else is applying. Wait. Use `terraform force-unlock` only if you are sure nobody is. |
| `gcloud compute ssh` asks to create a key or warns about NumPy | normal on first use; accept |
| anything left running after `cloud-down` | `make cloud-status`, then HANDOFF.md §4 |
