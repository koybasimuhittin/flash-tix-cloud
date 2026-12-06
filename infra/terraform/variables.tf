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
  description = "e2-medium for development, e2-standard-2 for load tests (both count 2 vCPUs)."
  type        = string
  default     = "e2-medium"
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
