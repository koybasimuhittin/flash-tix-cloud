# FlashTix local workflow. `make help` lists every target.
# MONOLITH=1 runs the same code as one process instead of three services:
#   MONOLITH=1 make up / down / logs / ps   (use the same MONOLITH value for every target)

COMPOSE := docker compose$(if $(MONOLITH), -f docker-compose.yml -f docker-compose.monolith.yml)
VENV    := .venv
# Interpreter for `make dev`: containers and CI run 3.12, so prefer it when installed.
PYTHON  ?= $(shell command -v python3.12 || command -v python3.13 || command -v python3)
PY      ?= $(VENV)/bin/python

.DEFAULT_GOAL := help
.PHONY: help dev keys up down clean logs ps psql db-check gateway-check report seed smoke oversell fe-dev test lint fmt

help: ## List targets
	@grep -E '^[a-z.-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-8s %s\n", $$1, $$2}'

dev: ## Create .venv with the shared library, ruff and pytest
	$(PYTHON) -m venv $(VENV)
	$(VENV)/bin/pip install -q -r requirements-dev.txt

keys: ## Generate local JWT RS256 keys into secrets/
	./scripts/gen-keys.sh

.env:
	cp .env.example .env

up: keys .env ## Build and start the stack, wait until healthy (gateway on http://localhost:8080)
	$(COMPOSE) up --build -d --wait

down: ## Stop the stack
	$(COMPOSE) down

clean: ## Stop the stack and delete its volumes
	$(COMPOSE) down -v

logs: ## Follow logs: make logs s=booking-service
	$(COMPOSE) logs -f $(s)

ps: ## List containers
	$(COMPOSE) ps

psql: ## Open psql as superuser: make psql db=bookingdb
	$(COMPOSE) exec postgres psql -U postgres -d $(or $(db),postgres)

db-check: ## Verify DB owners, per-service isolation and the read-only report role
	./scripts/check-db-setup.sh

gateway-check: ## Verify gateway routing, request ids and the booking rate limit (:8080)
	./scripts/check-gateway.sh

report: ## Write the daily sales report: make report [date=YYYY-MM-DD] (default: yesterday)
	@curl -s --fail-with-body -X POST "http://127.0.0.1:8091/reports/daily$(if $(date),?date=$(date))" && echo

seed: ## Create the demo events (idempotent) and re-arm the flash sale to open in 2 minutes
	@python3 scripts/seed.py

smoke: ## End-to-end check: holds, purchase, ticket PDF, 20-buyer race, oversell check
	@python3 scripts/smoke_test.py

oversell: ## No seat sold twice, sold <= capacity; strict=1 (after load tests) fails on unknown events
	@python3 scripts/check_oversell.py $(if $(strict),--strict)

fe-dev: ## Vite dev server on http://localhost:5173 (proxies /api to the gateway on :8080)
	cd frontend && npm install && npm run dev

test: ## Run all Python tests
	$(PY) -m pytest

lint: ## Lint and check formatting
	$(PY) -m ruff check .
	$(PY) -m ruff format --check .

fmt: ## Auto-fix lint issues and format
	$(PY) -m ruff check --fix .
	$(PY) -m ruff format .

# ── Cloud (Google Cloud; see docs/cloud-runbook.md) ─────────────────────────
TF_DIR := infra/terraform
# Terraform authenticates with the signed-in gcloud user's token, so
# `gcloud auth application-default login` is optional.
TF = GOOGLE_OAUTH_ACCESS_TOKEN="$$(gcloud auth print-access-token)" terraform -chdir=$(TF_DIR)
TF_STATE_BUCKET ?= $(shell gcloud config get-value project 2>/dev/null)-tfstate

.PHONY: tf-init tf-plan tf-apply tf-fmt
tf-init: ## Terraform init against the shared GCS state bucket (<project>-tfstate)
	$(TF) init -backend-config="bucket=$(TF_STATE_BUCKET)"

tf-plan: ## Terraform plan (reads infra/terraform/terraform.tfvars)
	$(TF) plan

tf-apply: ## Terraform apply
	$(TF) apply

tf-fmt: ## Format Terraform files
	terraform -chdir=$(TF_DIR) fmt -recursive

GCP_PROJECT ?= $(shell gcloud config get-value project 2>/dev/null)
GCP_REGION  ?= us-central1
REGISTRY    ?= $(GCP_REGION)-docker.pkg.dev/$(GCP_PROJECT)/flashtix
TAG         ?= $(shell git rev-parse --short HEAD)
# GKE nodes are amd64; Apple Silicon builds arm64 unless told otherwise.
BUILD := docker buildx build --platform linux/amd64 --push

.PHONY: images registry-login
registry-login: ## Let docker push to Artifact Registry (adds a credential helper, once)
	gcloud auth configure-docker $(GCP_REGION)-docker.pkg.dev --quiet

images: ## Build amd64 images and push them to Artifact Registry, tagged with the git short SHA
	$(BUILD) -f services/Dockerfile --build-arg SERVICE=auth    -t $(REGISTRY)/auth:$(TAG) services
	$(BUILD) -f services/Dockerfile --build-arg SERVICE=catalog -t $(REGISTRY)/catalog:$(TAG) services
	$(BUILD) -f services/Dockerfile --build-arg SERVICE=booking -t $(REGISTRY)/booking:$(TAG) services
	$(BUILD) -f services/monolith/Dockerfile -t $(REGISTRY)/monolith:$(TAG) services
	$(BUILD) -t $(REGISTRY)/gateway:$(TAG) gateway
	$(BUILD) -t $(REGISTRY)/frontend:$(TAG) frontend
	@echo "pushed $(REGISTRY)/*:$(TAG)"

# MONOLITH=1 deploys the same code as one Deployment (experiment E7; Terraform var monolith=true).
K8S_OVERLAY ?= infra/k8s/overlays/gke$(if $(MONOLITH),-monolith)
BOOKING_GSA := booking-svc@$(GCP_PROJECT).iam.gserviceaccount.com
LB_IP = $$(kubectl -n flashtix get svc gateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
CLOUD_CLIENT = set -a && . ./.env.cloud-client && set +a && FLASHTIX_DATA_VM=data-vm FLASHTIX_URL=http://$(LB_IP)
# deploy keeps the image tag that is running unless TAG is given on the command line (images are
# built per app change, not per commit): make images && make deploy TAG=<git short sha>
RUNNING_TAG = $(shell kubectl -n flashtix get deploy gateway -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null | sed 's/.*://')
DEPLOY_TAG = $(if $(filter command line,$(origin TAG)),$(TAG),$(or $(RUNNING_TAG),$(TAG)))
# Switching modes removes the other mode's pods and HPAs.
OTHER_MODE = $(if $(MONOLITH),auth-service catalog-service booking-service,monolith)

.PHONY: kube-credentials deploy experiment-config cloud-url cloud-seed cloud-smoke cloud-oversell
kube-credentials: ## Point kubectl at the GKE cluster
	gcloud container clusters get-credentials flashtix --zone $(GCP_REGION)-a --project $(GCP_PROJECT)

deploy: ## Apply the GKE overlay (Terraform renders its config first); MONOLITH=1 for E7
	kubectl kustomize $(K8S_OVERLAY) \
	  | sed -e 's#IMAGE_REGISTRY#$(REGISTRY)#g' -e 's#IMAGE_TAG#$(DEPLOY_TAG)#g' -e 's#BOOKING_GSA#$(BOOKING_GSA)#g' \
	  | kubectl apply -f -
	kubectl -n flashtix delete deploy,hpa --ignore-not-found $(OTHER_MODE)
	kubectl -n flashtix rollout status deploy --timeout=300s

# Knobs are Terraform variables, so every run's config.json records them. The defaults are the
# baseline: run it without VARS to go back. Keeps the Locust VM.
# The knobs are also written to EXP_VARS_FILE (local, gitignored): -var values last for one apply
# only, so a later `make loadtest-vm` (after a Spot preemption) would otherwise put the Terraform
# knobs (ticket_fn_max_instances, gke_min_nodes) back to their defaults in the middle of an
# experiment. cloud-up and cloud-down go back to the baseline and forget them.
EXP_VARS_FILE := infra/terraform/.experiment-vars
EXP_VARS = $(shell cat $(EXP_VARS_FILE) 2>/dev/null)
experiment-config: ## Set experiment knobs and redeploy: make experiment-config VARS='-var hpa_cpu_target=50'
	@printf '%s\n' "$(VARS)" > $(EXP_VARS_FILE)
	$(TF) apply -auto-approve -var locust_vm=true $(VARS)
	$(MAKE) --no-print-directory deploy $(if $(findstring monolith=true,$(VARS)),MONOLITH=1)

cloud-url: ## Print the gateway's public URL (changes after every cloud-down/up)
	@echo http://$(LB_IP)

cloud-seed: ## make seed against the cloud load balancer
	@$(CLOUD_CLIENT) python3 scripts/seed.py

cloud-smoke: ## make smoke against the cloud load balancer
	@$(CLOUD_CLIENT) python3 scripts/smoke_test.py

cloud-oversell: ## make oversell against the cloud (psql on data-vm over IAP); strict=1 after load tests
	@$(CLOUD_CLIENT) python3 scripts/check_oversell.py $(if $(strict),--strict)

# ── Start / stop the cloud stack between sessions ───────────────────────────
# Down leaves only cents per day: the data-vm disk, the stored images and files,
# and the GKE control plane (its zonal fee is covered by the GKE free tier).
GCP_ZONE  ?= $(GCP_REGION)-a
GKE_NODES ?= 1
RESIZE = gcloud container clusters resize flashtix --node-pool main --zone $(GCP_ZONE) --quiet --num-nodes

.PHONY: cloud-up cloud-down cloud-status
cloud-down: ## Stop everything billable: load balancer, GKE nodes, data-vm, report schedule
	-kubectl -n flashtix patch svc gateway -p '{"spec":{"type":"ClusterIP"}}'
	@rm -f $(EXP_VARS_FILE)
	$(TF) apply -auto-approve -var stack_up=false
	$(RESIZE) 0
	@$(MAKE) --no-print-directory cloud-status

cloud-up: ## Start the stack again (after cloud-down) and print the new URL
	@rm -f $(EXP_VARS_FILE)
	$(TF) apply -auto-approve -var stack_up=true
	$(RESIZE) $(GKE_NODES)
	kubectl -n flashtix patch svc gateway -p '{"spec":{"type":"LoadBalancer"}}'
	kubectl -n flashtix rollout status deploy --timeout=600s
	@until [ -n "$(LB_IP)" ]; do sleep 5; done
	@# A new load balancer answers only once its health checks pass (~1-2 min after the IP).
	@until curl -sf -o /dev/null -m 5 http://$(LB_IP)/gateway/healthz; do sleep 5; done
	@echo "up: http://$(LB_IP)"

cloud-status: ## What is billable right now (VMs, load balancer rules, GKE nodes)
	@echo "── VM instances (incl. GKE nodes)"; gcloud compute instances list --format='table(name,zone.basename(),status)'
	@echo "── forwarding rules (load balancers)"; gcloud compute forwarding-rules list --format='table(name,IPAddress)'

# ── Load testing (loadtest/README.md) ───────────────────────────────────────
.PHONY: loadtest-vm loadtest-vm-down loadtest
loadtest-vm: ## Create the Spot Locust VM (~$0.02/h), keeping the experiment knobs; cloud-down removes it too
	$(TF) apply -auto-approve -var locust_vm=true $(EXP_VARS)
	@until gcloud compute ssh locust --zone $(GCP_ZONE) --tunnel-through-iap --quiet \
	  --command 'test -x /opt/locust/bin/locust' 2>/dev/null; do sleep 10; done; echo "locust VM ready"

loadtest-vm-down: ## Delete the Locust VM, keep the rest of the stack up
	$(TF) apply -auto-approve -var locust_vm=false $(EXP_VARS)

loadtest: ## One experiment run: make loadtest exp=E1 label=run1 SHAPE=ramp USERS=600
	loadtest/run_experiment.sh $(exp) $(label)
