# Cloud runbook

How to set up, run and tear down FlashTix on Google Cloud. Sections marked *planned* get filled in as the Terraform and Kubernetes code lands.

**Cost rule:** the stack costs about **$0.21/h** while up (≈ $0.54/h during load tests). Left running 24/7 it would burn the $300 credit in under two months. **Always tear down after a session (§4).**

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

### Free-trial limits that shape the design
- **8 concurrent vCPUs** on Compute Engine while the billing account is a Free Trial (trial terms §3.1). GKE nodes, the data VM and the Locust VMs all count against it. The load-test peak needs about 14.
- **No quota increases** on a trial account.
- Upgrading to a full account lifts both limits and **keeps the remaining credit** (still expires 90 days after sign-up). After upgrading, usage beyond the credit is billed to the card, so the budget alerts (§3) matter.

## 3. Terraform (*planned*)

State lives in `gs://<project>-tfstate`, shared by both teammates. The first apply creates the **budget alerts (25 / 50 / 75 / 90 % of $300)** before anything billable.

## 4. Per-session checklist (*planned*: `make cloud-up` / `make cloud-down`)

After every session, check that nothing billable is left running:

```bash
gcloud compute instances list
gcloud compute forwarding-rules list
```

## 5. Cost checks

- Billing → Reports, filtered to the project, grouped by SKU. Check the day after each session.
- Record every session (date, hours, configuration, billed amount) in the project's budget log.
