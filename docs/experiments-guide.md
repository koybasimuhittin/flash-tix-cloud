# Running the experiments: guide for the teammate

From 2026-12-06 the experiments (step 10) are run by the teammate. Everything else exists and is tested: infrastructure, deploy, load-test harness, charts. This page goes from "no access yet" to "results committed". Background: [`HANDOFF.md`](HANDOFF.md) (state, rules, gotchas) and [`../loadtest/README.md`](../loadtest/README.md) (how the harness works).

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

- **Never leave the stack up.** It costs ≈ $0.21/h, or ≈ $0.31/h with the Locust VM. A forgotten night costs ≈ $3.
- After each session, note the date, hours and configuration (for the report's cost section). Billing → Reports shows the spend the next day.
- `cloud-up`/`cloud-down` and `loadtest-vm` run a non-interactive `terraform apply`. Don't run plain `make tf-apply` (it asks interactively and would bring the stack up).

## 4. The runs

Each `make loadtest` creates a fresh event and waits until every HPA is back at its minimum replicas. Then it runs Locust on the VM with no manual steps and copies everything to `loadtest/results/<exp>/<timestamp>-<label>/`. A run takes its shape's duration plus ~2 min. **Run every configuration twice.** Don't touch the cluster during a run.

**E1 (capacity), already done on 2026-12-06 if `loadtest/results/E1/` has two runs.** Look at `run.png` of those runs. The point where p95 or failures bend upwards is the capacity: call it `C` users. Use about **0.6 × C** as `USERS` for E2 and E7, so the system is loaded but not failing. (If E1 is missing: `make loadtest exp=E1 label=run1 SHAPE=ramp STEP=50 STEP_S=60 USERS=800`, then the same with `label=run2`.)

**E6: ticket-function max instances**, flash-sale shape (1000 seats sell out within seconds, so a burst of tickets):

```bash
for n in 1 5 20; do
  make experiment-config VARS="-var ticket_fn_max_instances=$n"
  make loadtest exp=E6 label=max$n-run1 SHAPE=flash USERS=1000 DURATION=300
  make loadtest exp=E6 label=max$n-run2 SHAPE=flash USERS=1000 DURATION=300
done
```

Look at: ticket latency (`e2e_*.csv`, bottom panel of `run.png`), plus `pubsub_backlog`, `pubsub_oldest_age_s` and `ticket_fn_instances` in `monitoring.csv`.

**E2: HPA CPU target** (set `USERS` from E1):

```bash
for t in 50 70 90; do
  make experiment-config VARS="-var hpa_cpu_target=$t"
  make loadtest exp=E2 label=t$t-run1 SHAPE=steady USERS=<0.6C> DURATION=600
  make loadtest exp=E2 label=t$t-run2 SHAPE=steady USERS=<0.6C> DURATION=600
done
```

Look at: p95 vs. pod-count over time. Pod-seconds come from `metrics.csv` (`hpa,*,current_replicas` × 5 s); they stand for cost.

**E7: monolith vs. microservices** (same `USERS`). The baseline microservices runs at 70 % are E2's `t70` runs.

```bash
make experiment-config VARS="-var monolith=true"     # deploys overlays/gke-monolith
make loadtest exp=E7 label=monolith-run1 SHAPE=steady USERS=<0.6C> DURATION=600
make loadtest exp=E7 label=monolith-run2 SHAPE=steady USERS=<0.6C> DURATION=600
make experiment-config                                # back to the baseline (microservices, 70 %, max 5)
```

Look at: total CPU (`deploy,*,cpu_millicores`), pod count, p95, and how fast replicas rise.

**Always end with `make experiment-config` (no VARS)**, so the next session starts from the baseline. Then run `make cloud-down`.

Session plan, if everything goes well: E6 ≈ 50 min, E2 ≈ 75 min, E7 ≈ 30 min. That is ≈ 3 h ≈ $1 in total. Two shorter sessions are fine too.

## 5. Charts and results

```bash
.venv/bin/python loadtest/plot.py run loadtest/results/E6/<run-dir>          # → <run-dir>/run.png
.venv/bin/python loadtest/plot.py compare report-e6-p95.png p95 max1=<dir> max5=<dir> max20=<dir>
#   metric: p95 | rps | failures | replicas:<hpa> | cpu:<deployment>
```

Commit the results with a PR: branch → `git add loadtest/results/<exp>` → commit → PR with `Closes #N` → merge when CI is green. **Never commit** `.env*`, `infra/terraform/terraform.tfvars`, Terraform state or `infra/k8s/overlays/*/generated/`. Those files are gitignored; still check `git status` before every commit.

## 6. When something goes wrong

| Symptom | Fix |
|---|---|
| `make loadtest` → "no load balancer IP" | run `make cloud-up` first |
| a run's `oversell.txt` is not clean | **stop and report it**: a seat was sold twice (has never happened) |
| failures right at the start of a run after `cloud-up` | cold pods. The first run of a session can be a throw-away warm-up (`exp=warmup`, delete the folder) |
| the Spot Locust VM was preempted (run ends early, `locust.log` cut off) | delete that run's folder, `make loadtest-vm`, and repeat the run |
| Terraform "Error acquiring the state lock" | someone else is applying. Wait. Use `terraform force-unlock` only if you are sure nobody is. |
| `gcloud compute ssh` asks to create a key or warns about NumPy | normal on first use; accept |
| anything left running after `cloud-down` | `make cloud-status`, then HANDOFF.md §4 |
