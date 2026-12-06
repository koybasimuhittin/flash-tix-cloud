output "project_number" {
  value = data.google_project.this.number
}

output "budget_name" {
  value = google_billing_budget.trial.name
}

output "data_vm_ip" {
  description = "Private IP of data-vm (Postgres :5432, Redis :6379)."
  value       = google_compute_address.data_vm.address
}

output "data_vm_ssh" {
  value = "gcloud compute ssh data-vm --zone ${var.zone} --tunnel-through-iap"
}

output "gke_credentials" {
  value = "gcloud container clusters get-credentials ${google_container_cluster.flashtix.name} --zone ${var.zone} --project ${var.project_id}"
}

output "image_registry" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "locust_ssh" {
  value = var.locust_vm && var.stack_up ? "gcloud compute ssh locust --zone ${var.zone} --tunnel-through-iap" : null
}
