# Budget alerts on the whole trial window, created before anything billable.
# Default recipients are the billing account's admins (email).
resource "google_billing_budget" "trial" {
  billing_account = var.billing_account
  display_name    = "flashtix-trial-credit"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]

    # Count gross usage, before the free-trial credit is applied:
    # that is exactly what eats the credit.
    credit_types_treatment = "EXCLUDE_ALL_CREDITS"

    custom_period {
      start_date {
        year  = tonumber(split("-", var.budget_start_date)[0])
        month = tonumber(split("-", var.budget_start_date)[1])
        day   = tonumber(split("-", var.budget_start_date)[2])
      }
      end_date {
        year  = tonumber(split("-", var.budget_end_date)[0])
        month = tonumber(split("-", var.budget_end_date)[1])
        day   = tonumber(split("-", var.budget_end_date)[2])
      }
    }
  }

  amount {
    specified_amount {
      currency_code = var.budget_currency
      units         = tostring(var.budget_amount)
    }
  }

  dynamic "threshold_rules" {
    for_each = var.budget_thresholds
    content {
      threshold_percent = threshold_rules.value
      spend_basis       = "CURRENT_SPEND"
    }
  }

  # No FORECASTED_SPEND rule: the API rejects forecast thresholds on a
  # custom period, and the trial window must be a custom period.

  depends_on = [google_project_service.apis]
}

data "google_project" "this" {
  project_id = var.project_id
}
