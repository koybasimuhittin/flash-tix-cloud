# Generated passwords. They live in Terraform state (a private bucket) and in Secret Manager,
# never in git or in instance metadata. Alphanumeric only, so they are safe inside URLs.
resource "random_password" "db" {
  for_each = toset(["auth", "catalog", "booking", "report", "redis"])

  length  = 32
  special = false
}

locals {
  data_vm_env = join("\n", [
    "AUTH_DB_PASSWORD=${random_password.db["auth"].result}",
    "CATALOG_DB_PASSWORD=${random_password.db["catalog"].result}",
    "BOOKING_DB_PASSWORD=${random_password.db["booking"].result}",
    "REPORT_DB_PASSWORD=${random_password.db["report"].result}",
    "REDIS_PASSWORD=${random_password.db["redis"].result}",
  ])
}

# One secret (one version) for the data VM keeps us inside Secret Manager's free tier
# (6 active versions, 10k accesses per month).
resource "google_secret_manager_secret" "data_vm_env" {
  secret_id = "data-vm-env"

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_version" "data_vm_env" {
  secret      = google_secret_manager_secret.data_vm_env.id
  secret_data = local.data_vm_env
}
