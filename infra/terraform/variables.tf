variable "project_id" {
  description = "GCP project ID (created by scripts/gcp-setup.sh)."
  type        = string
}

variable "billing_account" {
  description = "Billing account ID, XXXXXX-XXXXXX-XXXXXX."
  type        = string
}

variable "region" {
  description = "Region for every regional resource."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Zone for the GKE cluster and the VMs."
  type        = string
  default     = "us-central1-a"
}

# ── Budget ────────────────────────────────────────────────────────────────

variable "budget_currency" {
  description = "Currency of the billing account (a budget must use it). Ours is TRY."
  type        = string
  default     = "TRY"
}

variable "budget_amount" {
  description = "The trial credit expressed in budget_currency. 14700 TRY is about USD 300 at ~49 TRY/USD."
  type        = number
  default     = 14700
}

variable "budget_start_date" {
  description = "Start of the budget window (the trial start), YYYY-MM-DD."
  type        = string
  default     = "2026-09-27"
}

variable "budget_end_date" {
  description = "End of the budget window (the trial ends 90 days after its start), YYYY-MM-DD."
  type        = string
  default     = "2026-12-31"
}

variable "budget_thresholds" {
  description = "Alert thresholds as fractions of budget_amount. 0.4 is our USD 120 planning ceiling."
  type        = list(number)
  default     = [0.25, 0.4, 0.5, 0.75, 0.9]
}

# ── Network ───────────────────────────────────────────────────────────────

variable "subnet_cidr" {
  description = "Primary subnet: nodes, VMs and the report function's Direct VPC egress."
  type        = string
  default     = "10.10.0.0/24"
}

variable "pods_cidr" {
  description = "GKE pod range (secondary)."
  type        = string
  default     = "10.20.0.0/16"
}

variable "services_cidr" {
  description = "GKE service range (secondary). kube-dns gets an IP from here."
  type        = string
  default     = "10.30.0.0/20"
}

# ── Data VM ───────────────────────────────────────────────────────────────

variable "data_vm_machine_type" {
  description = "e2-standard-2: two dedicated vCPUs. The shared-core e2-medium sustains one vCPU, too little for Postgres and Redis behind 6 nodes."
  type        = string
  default     = "e2-standard-2"
}

variable "data_vm_disk_gb" {
  description = "Boot disk (also holds the Postgres and Redis data)."
  type        = number
  default     = 20
}

variable "redis_maxmemory" {
  description = "Redis maxmemory; with noeviction a full Redis rejects writes instead of dropping holds."
  type        = string
  default     = "256mb"
}

# ── GKE ───────────────────────────────────────────────────────────────────

variable "gke_min_nodes" {
  description = "Cluster Autoscaler minimum (experiment E3 compares 1 vs 2)."
  type        = number
  default     = 1
}

variable "gke_max_nodes" {
  description = "Cluster Autoscaler maximum. 6 nodes + data-vm + the Locust VM = 16 vCPUs (full account; the Free Trial capped the stack at 8 vCPUs, i.e. 2 nodes)."
  type        = number
  default     = 6
}

# ── Application config (rendered into the GKE overlay by k8s.tf) ──────────

variable "event_backend" {
  description = "log (first deploy) or pubsub (once the topic and the ticket function exist)."
  type        = string
  default     = "pubsub"
}

variable "hpa_cpu_target" {
  description = "CPU utilization target of every HPA, in percent (experiment E2: 50 / 70 / 90)."
  type        = number
  default     = 70
}

variable "readiness_probes" {
  description = "false removes the API pods' startup + readiness probes (experiment E8)."
  type        = bool
  default     = true
}

variable "monolith" {
  description = "Route every API through the monolith Deployment (experiment E7)."
  type        = bool
  default     = false
}

variable "kube_dns_ip" {
  description = "kube-dns ClusterIP: nginx needs an explicit resolver (kubectl get svc kube-dns -n kube-system)."
  type        = string
  default     = "10.30.0.10"
}

variable "organizer_email" {
  description = "Bootstrap organizer account (password is generated)."
  type        = string
  default     = "organizer@example.com"
}

variable "catalog_cache_enabled" {
  description = "Experiment E4 toggle."
  type        = bool
  default     = true
}

variable "mock_payment_latency_ms" {
  description = "Simulated payment provider latency."
  type        = number
  default     = 0
}

variable "gateway_access_log" {
  description = "/dev/stdout, or off during load tests (log volume is billed)."
  type        = string
  default     = "/dev/stdout"
}

variable "booking_rate_limit" {
  description = "Per-token booking rate limit per gateway pod (nginx limit_req)."
  type        = string
  default     = "5r/s"
}

# ── Functions ─────────────────────────────────────────────────────────────

variable "ticket_fn_max_instances" {
  description = "ticket-pdf max instances (experiment E6: 1 / 5 / 20)."
  type        = number
  default     = 5
}

variable "stack_up" {
  description = "false = make cloud-down: data-vm stopped, node autoscaling off, report schedule paused."
  type        = bool
  default     = true
}

# ── Load testing ──────────────────────────────────────────────────────────

variable "locust_vm" {
  description = "Create the Spot Locust VM (only for test runs; cloud-down removes it)."
  type        = bool
  default     = false
}

variable "locust_version" {
  description = "Locust version installed on the load-generator VM."
  type        = string
  default     = "2.48.0"
}
