# Handoff: continuing FlashTix on Google Cloud

Last updated **2026-12-07**. Read this file first when you continue the work on another machine, whether you are a person or an AI agent. **All experiments (step 10) have run; their results are in [`experiments-guide.md`](experiments-guide.md#5-results).** What is left is step 11. The detailed step plan and the course notes live in the private repo **`koybasimuhittin/flash-tix-course`** (`PROJECT-STATUS.md`, `project-docs/`).

## 1. Where everything is

| What | Where |
|---|---|
| This repo (submission repo: app + Terraform + manifests + Locust + report material) | `github.com/koybasimuhittin/flash-tix-cloud` (public) |
| Platform-neutral base app | `github.com/koybasimuhittin/flash-tix` (public). It is the `upstream` remote here, push disabled. **It must never get cloud code.** |
| Course docs, plan, status, design rationale, agent memory | `github.com/koybasimuhittin/flash-tix-course` (private) |
| GCP project | `flashtix-cmpe48a` (number 776465575685), region `us-central1`, zone `us-central1-a` |
| Billing | account `0155A0-4B3348-B7D707`, billed in **TRY**; a full account since 2026-12-06 (the Free Trial's 8-vCPU cap is gone). The trial credit stays, but **spend beyond it is charged to the card** |
| Terraform state | `gs://flashtix-cmpe48a-tfstate` (versioned), shared |
| Budget alert | `flashtix-trial-credit`: ₺14,700 ≈ $300, at 25 / 40 / 50 / 75 / 90 % of usage before credits |
| Trial credit expiry | **≈ 2026-12-26** (the trial started ≈ 2026-09-27). Finish all cloud work, screenshots and the demo video before Dec 25. |
| Deadline | final report, presentation and video ≈ late December 2026 (exact dates not announced) |

## 2. Progress (steps from the plan)

| Step | State |
|---|---|
| 0: decisions (repo, trial, deadlines) | done |
| 1: tools, setup wizard, quotas, budget alerts | done (PRs #2, #3, #5) |
| 2: Pub/Sub publisher, GCS storage, `ticket_pdf` + `daily_report` functions | done (PR #7) |
| 3: network, Cloud NAT, data-vm (Postgres 16 + Redis 7) | done, applied and verified (PR #9) |
| 3: GKE cluster, Artifact Registry, files bucket, manifests | done (images `:da969f4` in Artifact Registry) |
| 4: first deploy with `EVENT_BACKEND=log` | done 2026-12-06. All pods Ready on 1 node; `make cloud-seed` OK; `make cloud-smoke` passes up to the ticket step, as expected without Pub/Sub. |
| 5: Pub/Sub topic + push subscription + DLQ + `ticket-pdf` function | done 2026-12-06. `make cloud-smoke` passes in full: the PDF arrives through Pub/Sub → function → GCS, and the 20-buyer race leaves exactly 1 winner. `make cloud-oversell` is clean. |
| 6: `daily-report` function (Direct VPC egress) + Cloud Scheduler | done 2026-12-06 (PR #13). A manual Scheduler run wrote `reports/2026-12-05.csv`. |
| 7: `make cloud-up` / `cloud-down` / `cloud-status` | done 2026-12-06; the full down → up → smoke → down cycle was tested |
| 8: README cloud section + runbook | done: README "Run it on Google Cloud" (PR #30) and `docs/cloud-runbook.md` |
| 9: Locust code (`loadtest/`), Spot Locust VM, `make loadtest` | done 2026-12-06. A 60-user trial run worked end to end (0 failures, ticket PDF ≈ 1.1 s after purchase). See `loadtest/README.md`. |
| 10: experiments E1, E6, E2, E7 (must); E3, E4, E8 (should) | **done 2026-12-06/07**, every configuration at least twice (PRs #33, #40, #41, #44; `loadtest/results/`). E1 on 2 nodes: knee ≈ 200 users; on 6 nodes p95 stays under 1 s up to 300–400 users. Results and readings: [`experiments-guide.md` §5](experiments-guide.md#5-results). Knobs: `make experiment-config VARS=…` (`hpa_cpu_target`, `ticket_fn_max_instances`, `monolith`, `gke_min_nodes`, `catalog_cache_enabled`, `readiness_probes`). |
| 11: report, ≤2-min video, presentation | presentation in `docs/presentation/` with every experiment's results (PRs #39, #40); the actual spend is still missing. Report and video todo (the user writes the text; the agent makes charts/diagrams and checks numbers) |

## 3. Continue on a new laptop

```bash
brew install --cask gcloud-cli
brew install hashicorp/tap/terraform docker-buildx colima docker
gcloud components install kubectl gke-gcloud-auth-plugin
echo 'export PATH="/opt/homebrew/share/google-cloud-sdk/bin:$PATH"' >> ~/.zshrc
gcloud auth login
gcloud config set project flashtix-cmpe48a
git clone https://github.com/koybasimuhittin/flash-tix-cloud.git && cd flash-tix-cloud
git remote add upstream https://github.com/koybasimuhittin/flash-tix.git && git remote set-url --push upstream DISABLE
printf 'project_id      = "flashtix-cmpe48a"\nbilling_account = "0155A0-4B3348-B7D707"\n' > infra/terraform/terraform.tfvars
make tf-init
make tf-apply          # also re-renders infra/k8s/overlays/gke/generated/ and .env.cloud-client from state
make kube-credentials
colima start && make registry-login
```

Everything secret is reproducible from Terraform state. Nothing secret is in git:
- DB/Redis passwords (also in Secret Manager `data-vm-env`)
- JWT keys
- the organizer password (in `.env.cloud-client` after `tf-apply`)

## 4. Cost rules and teardown

- Rates (estimates from list prices): up and idle ≈ **$0.18/h** (1 node + e2-standard-2 VM + LB + NAT), load test at peak ≈ **$0.55/h** (6 nodes + the Locust VM). Total plan ≈ $51–56, ceiling $120. **Never spend more than the trial credit:** the account is a full one now, so anything beyond the credit, or after it expires, goes to the card.
- **Never leave it running.** Start a session with `make cloud-up` (prints the new URL) and end it with `make cloud-down`. That command ends with `make cloud-status`; expect `data-vm TERMINATED` and no forwarding rules. Details: `docs/cloud-runbook.md` §4.
- **The stack is DOWN between sessions.** A plain `make tf-apply` brings it up (`stack_up` defaults to true), so run `make cloud-down` afterwards.
- Peak is **16 vCPUs**: GKE max 6 × e2-standard-2 + data-vm 2 + one Locust VM 2 (`E2_CPUS` quota: 24). Sizing and its reasons: `docs/cloud-runbook.md` §2. Until 2026-12-06 the Free Trial capped the stack at 8 vCPUs (2 nodes); E1 `run1` and `run2` were measured on that layout, every later run on the 16-vCPU one.

## 5. Working rules (agreed with the user)

1. **Agent writes all code** and explains it. Every PR body has a **"How it works"** section (the user presents and defends it) and an "Alternatives considered" section with costs.
2. **Git:** one issue → one branch → atomic Conventional Commits → a PR with `Closes #N`. Stage files by explicit path.
   - **No review or approval step:** when CI is green, merge it yourself (`gh pr merge N --merge --delete-branch --match-head-commit <sha>`). Never merge red CI, and never push to `main` directly.
3. **Tests stay minimal:** a few main-path tests for new code. The existing CI jobs (`python`, `data`, `frontend`, `e2e` ×2, `terraform`) must stay green.
4. **Standing approvals from the user:**
   - create, apply and destroy any GCP resource **within the plan** without asking, and report the spend
   - stop only for anything above the $120 ceiling, a billing-account upgrade, or new paid services
   - resizing Colima (`--cpu 4 --memory 6`) is allowed if builds run out of memory
   - the teammate gets access to run the experiments (2026-12-06); only one person drives the cloud at a time
5. **Don't stop between steps, and don't ask questions.** Decide from the docs and give short progress notes. The user only does browser-only actions (sign-ins).
6. **Never mention** last year's reference project from the course anywhere, or any earlier repo of this app or a "migration". Explain choices on their own merits.
7. **Never commit secrets:** `.env*`, `secrets/`, `*.tfvars`, Terraform state, `infra/k8s/overlays/gke/generated/`, service-account keys.
8. **Same code locally and in the cloud:** differences only via env (`EVENT_BACKEND`, `STORAGE_BACKEND`, URLs, credentials). `make up && make seed && make smoke` must keep working locally.
9. **Measurements must be clean:** probes on every Deployment, no manual changes during runs, each experiment at least twice, the config snapshot saved with the results, and `make oversell strict=1` after each run.
10. Reply to the user in their language (mostly Turkish). Code, docs and commits are in English.

## 6. Gotchas learned

- **nginx in GKE** ignores DNS search domains, so the gateway uses FQDN upstreams and `GATEWAY_RESOLVER` = the kube-dns ClusterIP. The default is `10.30.0.10`; check it with `kubectl get svc kube-dns -n kube-system`.
- **Redis config** allows comments only on their own lines. A trailing `# …` gives "wrong number of arguments", and the service won't start.
- The **data-vm startup script runs on every boot** and is idempotent. Rerun it with `sudo google_metadata_script_runner startup`. SSH: `gcloud compute ssh data-vm --zone us-central1-a --tunnel-through-iap`.
- **Budgets:** a custom-period budget rejects `FORECASTED_SPEND` thresholds. Budgets must use the billing currency (TRY).
- **`PREEMPTIBLE_CPUS` quota is 0**, so Spot VMs count against the normal CPU quota.
- **Apple Silicon:** images are built with `docker buildx build --platform linux/amd64` (`make images`). A dangling `~/.docker/cli-plugins/docker-buildx` link left by an uninstalled Docker Desktop breaks buildx; Homebrew's `docker-buildx` works.
- **zsh:** quote globs (`--include='*.py'`). `timeout` and `tac` don't exist on macOS.
- **New load balancer warm-up:** the IP appears 1–2 min before the LB forwards traffic. `make cloud-up` waits for `/gateway/healthz`, so run seed and smoke only after it prints `up:`.
- **First requests after cloud-up can be slow** (cold pods, bcrypt on one auth pod). One `make cloud-seed` timed out right after cloud-up; rerunning it works.
- **Locust VM:** `make loadtest-vm` installs Locust on first boot (~2 min). `cloud-down`/`cloud-up` delete it (`locust_vm` defaults to false).
- **Terraform auth:** the `make tf-*` targets use `gcloud auth print-access-token`, so application-default credentials aren't needed.
