# FlashTix

A flash-sale event-ticketing system. When sales open, many buyers hit the same event's seats at the same moment: FlashTix holds seats atomically, never sells a seat twice, and generates PDF tickets in the background.

**Demo video (1:42):** [youtube.com/watch?v=unoHUmfSvmU](https://www.youtube.com/watch?v=unoHUmfSvmU). It shows FlashTix running on Google Cloud: a purchase on the site, the GKE workloads, the `ticket-pdf` function's log and the ticket in Cloud Storage.

**Term project report:** [`docs/report.pdf`](docs/report.pdf) covers the architecture, deployment, the eight Locust experiments with their results, and the cost.

- **Three FastAPI services:** `auth` (accounts, JWT), `catalog` (events, seat layouts, Redis cache), `booking` (seat holds in Redis via Lua scripts, purchases, tickets).
- **nginx gateway:** one entry point, per-user rate limit, request ids.
- **React frontend.**
- **PostgreSQL 16 + Redis 7.** Any other environment should run the same major versions as compose.
- **Worker service:** renders a PDF ticket after every purchase and writes a CSV of each day's sales.

```
browser ──► gateway (nginx) ──┬─► auth-service ──────► Postgres authdb
            :8080             ├─► catalog-service ───► Postgres catalogdb, Redis (cache)
                              ├─► booking-service ───► Postgres bookingdb, Redis (holds)
                              │        │ booking.confirmed (HTTP)
                              │        ▼
                              │     worker ──► storage  tickets/<id>.pdf, reports/<date>.csv
                              └─► frontend        (reads bookings as a read-only role)
```

## Run it locally

Everything runs in Docker Compose.

### Prerequisites

- Docker with Compose v2 (on macOS e.g. [Colima](https://github.com/abiosoft/colima): `colima start`; the default 2 CPU / 4 GiB is enough)
- `make`, `openssl`, `curl`
- Python 3.12+ on the host (the `make seed` / `smoke` / `oversell` scripts use only the standard library)

### Start

```bash
git clone https://github.com/koybasimuhittin/flash-tix-cloud.git
cd flash-tix-cloud
make up      # creates .env and JWT keys, builds every image, waits until all are healthy
make seed    # demo events; the 1000-seat flash sale opens 2 minutes after each run
make smoke   # end-to-end check (must end with "smoke test passed")
```

Open <http://localhost:8080>. Log in as the organizer `organizer@example.com` / `organizer-local-pass` (from `.env`), or register a customer in the UI.

| Command | What it does |
|---|---|
| `make up` / `make down` / `make clean` | start (and wait for health) / stop / stop and **delete all data** |
| `make seed` | demo events through the API; idempotent; re-arms the flash sale to open in 2 min |
| `make smoke` | holds and conflicts, purchase, ticket PDF, 20 concurrent buyers on one seat (exactly 1 wins), oversell check |
| `make oversell [strict=1]` | proof that no seat was sold twice and no event beyond its capacity |
| `make report [date=YYYY-MM-DD]` | write the daily sales report (default: yesterday, Istanbul time) |
| `make logs s=booking-service`, `make ps` | follow one service's logs / list containers |
| `make psql db=bookingdb` | psql as the Postgres superuser |
| `make db-check`, `make gateway-check` | verify database isolation / gateway routing and rate limit |
| `make help` | every target |

**Monolith mode:** `MONOLITH=1 make up` runs the same code as **one** process instead of three services, behind the same gateway (use `MONOLITH=1` with `down`/`logs` too). `make seed && make smoke` work unchanged.

**The worker is internal-only:** its endpoints (`POST /tickets`, `POST /reports/daily`) have no authentication, so the gateway has no route to it. Only booking-service and `make report` (on `127.0.0.1:8091`) call it; never expose it on a public network.

### Tests and lint

```bash
make dev     # .venv with the shared library, all service dependencies, ruff, pytest
make lint    # ruff check + ruff format --check
make test    # pytest; database tests use the running stack (Postgres :5433, Redis :6380)
```

CI (GitHub Actions) runs lint and tests, the database and gateway checks, the frontend build and tests, and the full `make up → seed → smoke → report` chain on a fresh machine, once for the microservices and once for the monolith.

### Troubleshooting

- **Tickets never become ready / `Permission denied` in the worker logs:** your `flashtix_storage` volume was created by an older version as root. Run `make clean` (or `docker volume rm flashtix_storage`) once, then `make up`.
- **401 everywhere after switching branches or worktrees:** every service must use the same `secrets/` keys. Run `make down && make up` from one checkout.
- **Port 8080 / 5433 / 6380 / 8091 already in use:** stop the other program or another FlashTix stack (`make down`).
- **The build runs out of memory (Colima):** `colima stop && colima start --cpu 4 --memory 6`.

### Repository layout

```
services/   common (flashtix_common), auth, catalog, booking, worker, monolith   (FastAPI, Python 3.12)
gateway/    nginx template          frontend/   React app
infra/      postgres init script, terraform/ (all of Google Cloud), k8s/ (kustomize base + gke overlay)
functions/  ticket_pdf, daily_report (Cloud Functions gen2)
loadtest/   Locust users, shapes, experiment runner, charts, results/
scripts/    seed, smoke, oversell, checks, gcp-setup.sh (one-time cloud wizard)
docs/       report.pdf, cloud runbook, experiments guide, presentation
```


## Run it on Google Cloud

The same images and code, configured through environment variables only (`EVENT_BACKEND=pubsub`, `STORAGE_BACKEND=gcs`, URLs, credentials). Everything is Terraform (`infra/terraform/`) plus one kustomize overlay (`infra/k8s/overlays/gke/`). Region `us-central1`, sized for 16 vCPUs at peak (6 nodes, the data VM and the load generator).

```
Locust VM (Spot) ─┐
browser ──────────┴► L4 load balancer ─► GKE Standard, zonal, 1–6 × e2-standard-2 (Cluster Autoscaler)
                                          gateway ─► auth · catalog · booking · frontend   (Deployments + HPA)
                                                          │ private IP              │ Pub/Sub publish
                                                          ▼                         ▼
                              data-vm (e2-standard-2, no public IP)    topic booking-confirmed
                              PostgreSQL 16 + Redis 7                    │ push (OIDC), retry, DLQ
                                    ▲                                    ▼
                                    │ Direct VPC egress        Cloud Function ticket-pdf ─► GCS tickets/
            Cloud Scheduler ─► Cloud Function daily-report ─────────────────────────────► GCS reports/
```

### From zero to a running stack

Prerequisites: `gcloud`, `terraform`, `kubectl` + `gke-gcloud-auth-plugin`, Docker with buildx, Python 3.12+. Details and the cost rules: [`docs/cloud-runbook.md`](docs/cloud-runbook.md). Run everything from the root of this repository (the clone from [Run it locally](#run-it-locally)).

```bash
scripts/gcp-setup.sh            # once: login, project, billing, state bucket, quota check (browser steps)
printf 'project_id      = "<project>"\nbilling_account = "<billing-account-id>"\n' > infra/terraform/terraform.tfvars
make tf-init && make tf-apply   # ~15 min the first time: network, data-vm, GKE, registry, bucket, Pub/Sub, functions
make kube-credentials
make registry-login && make images     # amd64 images tagged with the git short SHA
make deploy                     # the GKE overlay; Terraform rendered its config and secrets
make cloud-url                  # http://<load-balancer-ip>
make cloud-seed && make cloud-smoke    # demo events; end-to-end check incl. the PDF via Pub/Sub
```

Two things to check on a new Google Cloud account:

- **Budget alert currency.** `budget.tf` creates a budget alert, and a budget must use the billing account's currency. The defaults fit our account (TRY, trial window 2026-09-27 to 2026-12-31). For any other account, add these to `terraform.tfvars` before `make tf-apply` (see `infra/terraform/terraform.tfvars.example`):

  ```hcl
  budget_currency   = "USD"
  budget_amount     = 300
  budget_start_date = "2026-09-27"   # the day the trial started
  budget_end_date   = "2026-12-31"
  ```

- **The load balancer needs 1–2 minutes** after the first `make deploy`. Until then `make cloud-url` prints `http://` without an address. Run `make cloud-seed` once the address answers; if the first try times out (cold pods), run it again.

### Every session after that

```bash
make cloud-up      # ~4 min: data-vm, 1 node, load balancer; prints the new URL
make cloud-down    # ~3 min: everything billable stopped; ends with cloud-status
```

Load tests: [`loadtest/README.md`](loadtest/README.md). Tear it all down for good with `terraform -chdir=infra/terraform destroy`.

## Frontend

The UI is a single-page app in `frontend/`: Vite, React 19, TypeScript and react-router, styled with Tailwind CSS v4 and shadcn/ui components (`src/components/ui/`). The design tokens are CSS variables at the top of `src/styles.css`.

| Route | Page |
|---|---|
| `/` | Upcoming events, with search and city filter |
| `/events/:id` | Sales countdown and seat map. Pick up to 6 seats → **Hold** → **Pay (mock)** |
| `/login`, `/register` | Accounts; the JWT is kept in `localStorage` |
| `/bookings` | My tickets. **Download ticket (PDF)** appears once the ticket is generated |
| `/organizer`, `/organizer/new` | Organizer only: sold / held / capacity per event, daily report CSV, create event |

### Run it

- **With the stack:** `make up` builds the `frontend` image (Node 22 build, nginx serve) and the gateway serves it at <http://localhost:8080>.
- **Live reload while editing:** keep the stack up and run `make fe-dev`. It opens <http://localhost:5173> and Vite proxies `/api` to the gateway on `:8080`.
- **Checks** (all three run in the CI `frontend` job):

  ```bash
  cd frontend
  npm ci
  npm run typecheck   # tsc --noEmit
  npm test            # vitest: seat states, clock offset, API error mapping
  npm run build       # production bundle in dist/
  ```

  Use Node 22 (or 24); vitest does not support Node 23. `frontend/.nvmrc` pins 22, so with nvm run `cd frontend && nvm use`.

Log in as the bootstrap organizer from `.env` (`organizer@example.com` / `organizer-local-pass` locally) to see the organizer pages. Register customers in the UI.

### How it talks to the backend

- **One entry point.** Every request goes to the nginx gateway as a relative `/api/...` URL, so the same build works behind any host that runs the gateway.
- **One wrapper.** `src/api.ts` is the only code that calls `fetch`.
  - It adds `Authorization: Bearer <token>`.
  - It turns `{"detail": {"code": ...}}` errors into an `ApiError` with a `code`.
  - It logs the user out when an authenticated request gets 401.
  - It shows the gateway's 429 as "slow down".
- **Polling, not WebSockets.**
  - The event page polls `GET /api/booking/events/{id}/availability` every 3 s. That endpoint reads Redis only.
  - The "My events" page sends **one** batch stats request every 5 s, so the per-user rate limit is never hit.
  - Polling pauses while the tab is hidden.
- **Server time for countdowns.** Each availability response carries `server_time`. The page keeps the offset from the local clock, measured at the midpoint of the round trip. The sales countdown and the hold timer therefore follow the server, even if the laptop clock is wrong.
- **Authenticated downloads.** Tickets and reports need the Authorization header, so a plain link would fail. Instead the page:
  1. fetches the file with the header,
  2. turns the response into a blob,
  3. creates an object URL,
  4. clicks a temporary link to save it.
