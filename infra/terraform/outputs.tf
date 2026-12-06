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
