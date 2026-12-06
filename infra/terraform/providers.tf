provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone

  # Billing budgets and other client-based APIs need a quota project when
  # Terraform runs with user credentials.
  billing_project       = var.project_id
  user_project_override = true
}
