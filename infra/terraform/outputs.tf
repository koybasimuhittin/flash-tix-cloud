output "project_number" {
  value = data.google_project.this.number
}

output "budget_name" {
  value = google_billing_budget.trial.name
}
