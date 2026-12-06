# Cloud runbook

How to set up, run and tear down FlashTix on Google Cloud. Sections marked *planned* are not written yet.

**Cost rule:** the stack costs about **$0.18/h** while up and idle, and up to ≈ **$0.55/h** during a load test with all 6 nodes (estimates from list prices). Left running 24/7 it would burn the $300 credit in about two months. The billing account is a full account: **spend beyond the credit is charged to the card.** **Always tear down after a session (§4).**

## 1. Local tools (once per machine)

```bash
brew install --cask gcloud-cli
brew install hashicorp/tap/terraform
gcloud components install kubectl gke-gcloud-auth-plugin
```

The Homebrew cask puts `kubectl` and `gke-gcloud-auth-plugin` in the SDK's own `bin` directory. Add it to your shell:

```bash
echo 'export PATH="/opt/homebrew/share/google-cloud-sdk/bin:$PATH"' >> ~/.zshrc
```

Docker builds images for GKE with `docker buildx build --platform linux/amd64` (Apple Silicon hosts build arm64 by default).

## 2. One-time Google Cloud setup (wizard)

```bash
scripts/gcp-setup.sh
```

It walks through the steps only a human can do, in 8 stages:

| # | Stage | Result |
|---|---|---|
| 1 | Check local tools | — |
| 2 | `gcloud auth login` + application-default login | credentials for gcloud and Terraform |
| 3 | Pick or create the project | `GCP_PROJECT_ID`, region, zone |
| 4 | Link billing, read the trial credit page | `GCP_BILLING_ACCOUNT`, `TRIAL_START_DATE`, `TRIAL_CREDIT_REMAINING`, `BILLING_ACCOUNT_KIND` |
| 5 | Enable base APIs (Compute, billing, budgets, storage, IAM) | — |
| 6 | Create the Terraform state bucket `<project>-tfstate` (private, versioned) | `TF_STATE_BUCKET` |
| 7 | Teammate: project Owner + Billing Account Costs Manager (Console), GitHub collaborator | `TEAMMATE_GITHUB` |
| 8 | Read Compute Engine quotas | `QUOTA_*` |

Values land in **`.env.cloud`** (gitignored). Re-running the wizard is safe: it offers saved values as defaults and skips what already exists.

**The second teammate**, after accepting the invites, runs only:

```bash
gcloud auth login
gcloud auth application-default login
gcloud config set project <project-id>
```

### Sizing: 16 vCPUs at peak
- Until 2026-12-06 the billing account was a Free Trial, which allows **8 concurrent vCPUs** on Compute Engine (trial terms §3.1) and no quota increases. The stack was sized for that: 2 nodes, an e2-medium data VM, one Locust VM. Experiment E1 in `loadtest/results/E1/` ran on that layout: the two nodes ran out of CPU at ≈ 200 users.
- On 2026-12-06 the account was upgraded to a full account. The trial credit stays, but **spend beyond it, or after it expires, is charged to the card**, so the budget alerts and the cost checks (§5) matter more than before.
- The stack is now sized for 16 vCPUs at peak:

  | Machine | Count | vCPUs |
  |---|---|---|
  | GKE node e2-standard-2 (autoscaler 1–6) | ≤ 6 | ≤ 12 |
  | data-vm e2-standard-2 | 1 | 2 |
  | Locust VM e2-standard-2, Spot, only during tests (master + workers on one machine) | 0–1 | 0–2 |
  | **Peak** | | **16** |

- **The Cluster Autoscaler adds a node only for pods that do not fit by their CPU requests**, never for CPU usage. With the old requests every pod at its HPA maximum fitted on 2 nodes (2,879m requested of 3,860m allocatable), so a higher node maximum alone changes nothing. Requests and HPA maximums are sized together:

  | Deployment | CPU request | CPU limit | HPA min–max | Requests at max |
  |---|---|---|---|---|
  | auth-service | 400m | 1000m | 1–8 | 3,200m |
  | booking-service | 400m | 1000m | 1–8 | 3,200m |
  | catalog-service | 200m | 1000m | 1–6 | 1,200m |
  | gateway | 50m | 500m | 1–4 | 200m |
  | frontend | 25m | 200m | 1 | 25m |
  | **Total** | | | | **7,825m** |

  - **Why these numbers.** An e2-standard-2 node has 1,930m allocatable, and the per-node system pods request ≈ 400m of it, so 6 nodes leave ≈ 8,700m for the application (estimate). In E1 auth and booking each used ≈ 2 cores at the limit and catalog ≈ 0.5, so auth and booking get equal shares and catalog a quarter.
  - **Why not more, smaller pods.** Postgres has `max_connections = 300` and every replica may open 10 connections (pool 5 + overflow 5). 8 + 8 + 6 replicas use at most 220.
  - The limit stays at 1000m: a service is one Python process and cannot use more than one core.

### Quotas read on 2026-12-06 (project `flashtix-cmpe48a`)

| Quota | Limit | Note |
|---|---|---|
| `CPUS` (us-central1) | 200 | |
| `E2_CPUS` (us-central1) | 24 | |
| `CPUS_ALL_REGIONS` | 32 | The peak of 16 vCPUs fits; `E2_CPUS` (24) is the tighter one. |
| `PREEMPTIBLE_CPUS` (us-central1) | 0 | So Spot VMs count against the normal `CPUS` quota. |
| `IN_USE_ADDRESSES` (us-central1) | 8 | We need 3 (Locust VM, LB, NAT). The nodes have no external IP. |
| `SSD_TOTAL_GB` (us-central1) | 500 | We use pd-standard, which doesn't count here. |
| `NETWORKS` | 5 (1 used by `default`) | |

## 3. Terraform

```bash
cp infra/terraform/terraform.tfvars.example infra/terraform/terraform.tfvars   # fill in project + billing account
make tf-init     # shared state in gs://<project>-tfstate
make tf-plan
make tf-apply
```

- The `make` targets pass `gcloud auth print-access-token` to Terraform, so `gcloud auth login` is enough. Application-default credentials are optional.
- State lives in `gs://<project>-tfstate` (versioned), shared by both teammates.
- **Budget alerts come first** (`budget.tf`):
  - one budget over the whole trial window (custom period from the trial start to the end of December), on usage **before** credits
  - thresholds at 25 / 40 / 50 / 75 / 90 % of the credit; 40 % ≈ our $120 planning ceiling
  - emails go to the billing account admins
- **Currency:** the billing account bills in **TRY**, and a budget must use the account's currency. `budget_amount = 14700` is about $300 at ~49 TRY/USD; update it if the rate moves a lot.
- Forecast-based thresholds are not allowed on a custom period, so all thresholds use actual spend.

## 4. Per-session checklist

```bash
make cloud-up        # ~5-8 min: data-vm starts, 1 GKE node, load balancer; prints the new URL
make cloud-seed      # optional: re-arm the flash sale
# ... work ...
make cloud-down      # ~3 min: load balancer removed, nodes to 0, data-vm stopped, report schedule paused
```

`make cloud-down` ends with `make cloud-status`. Expect `data-vm TERMINATED`, no other instances and no forwarding rules. Run `make cloud-status` again whenever in doubt.

How it works:
- **Terraform variable `stack_up`.** `false` stops data-vm (`desired_status`), turns off node autoscaling and pauses the report schedule. With autoscaling still on, the Pending pods would make the autoscaler start a node again right away.
- **Node count.** `gcloud container clusters resize` sets it to 0 or `GKE_NODES` (default 1). Terraform ignores `node_count`.
- **Load balancer.** The gateway Service switches between `ClusterIP` and `LoadBalancer`; GKE deletes or creates the forwarding rule. The external IP changes every time (`make cloud-url`).
- **What keeps existing while down** (cents per day): the data-vm disk with all data, the GKE control plane (the zonal fee is covered by the GKE free tier), images, buckets, Pub/Sub, functions, secrets.
- A plain `make tf-apply` uses `stack_up = true`, so it also brings the stack up. Only use it when you mean to.

## 5. Cost checks

- Billing → Reports, filtered to the project, grouped by SKU. Check the day after each session.
- Record every session (date, hours, configuration, billed amount) in the project's budget log.
