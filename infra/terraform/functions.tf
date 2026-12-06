# Two gen2 (Cloud Run) HTTP functions. Each zip = main.py + requirements.txt + the worker's own
# rendering/report module, so the cloud renders exactly what the local worker renders.
locals {
  fn_dir     = "${path.module}/../../functions"
  worker_dir = "${path.module}/../../services/worker/worker_svc"
}

data "archive_file" "ticket_pdf" {
  type        = "zip"
  output_path = "${path.module}/.build/ticket_pdf.zip"
  source {
    filename = "main.py"
    content  = file("${local.fn_dir}/ticket_pdf/main.py")
  }
  source {
    filename = "requirements.txt"
    content  = file("${local.fn_dir}/ticket_pdf/requirements.txt")
  }
  source {
    filename = "worker_svc/__init__.py"
    content  = file("${local.worker_dir}/__init__.py")
  }
  source {
    filename = "worker_svc/tickets.py"
    content  = file("${local.worker_dir}/tickets.py")
  }
}

data "archive_file" "daily_report" {
  type        = "zip"
  output_path = "${path.module}/.build/daily_report.zip"
  source {
    filename = "main.py"
    content  = file("${local.fn_dir}/daily_report/main.py")
  }
  source {
    filename = "requirements.txt"
    content  = file("${local.fn_dir}/daily_report/requirements.txt")
  }
  source {
    filename = "worker_svc/__init__.py"
    content  = file("${local.worker_dir}/__init__.py")
  }
  source {
    filename = "worker_svc/reports.py"
    content  = file("${local.worker_dir}/reports.py")
  }
}

resource "google_storage_bucket" "fn_source" {
  name                        = "${var.project_id}-fn-source"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true
}

# The object name carries the zip's hash, so a code change redeploys the function.
resource "google_storage_bucket_object" "ticket_pdf" {
  name   = "ticket_pdf-${data.archive_file.ticket_pdf.output_md5}.zip"
  bucket = google_storage_bucket.fn_source.name
  source = data.archive_file.ticket_pdf.output_path
}

resource "google_storage_bucket_object" "daily_report" {
  name   = "daily_report-${data.archive_file.daily_report.output_md5}.zip"
  bucket = google_storage_bucket.fn_source.name
  source = data.archive_file.daily_report.output_path
}

# Gen2 builds run in Cloud Build as the Compute default service account (new projects).
resource "google_project_iam_member" "build_sa" {
  project = var.project_id
  role    = "roles/cloudbuild.builds.builder"
  member  = "serviceAccount:${data.google_project.this.number}-compute@developer.gserviceaccount.com"
}

# ── ticket-pdf ────────────────────────────────────────────────────────────

resource "google_service_account" "ticket_fn" {
  account_id   = "ticket-fn"
  display_name = "ticket-pdf function: writes tickets/"
}

resource "google_storage_bucket_iam_member" "ticket_fn_writes" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.objectUser" # create + overwrite (idempotent redelivery)
  member = "serviceAccount:${google_service_account.ticket_fn.email}"
}

resource "google_cloudfunctions2_function" "ticket_pdf" {
  name     = "ticket-pdf"
  location = var.region

  build_config {
    runtime     = "python312"
    entry_point = "handle_push"
    source {
      storage_source {
        bucket = google_storage_bucket.fn_source.name
        object = google_storage_bucket_object.ticket_pdf.name
      }
    }
  }

  service_config {
    available_memory      = "512Mi"
    timeout_seconds       = 60
    max_instance_count    = var.ticket_fn_max_instances # experiment E6: 1 / 5 / 20
    min_instance_count    = 0
    ingress_settings      = "ALLOW_INTERNAL_ONLY" # Pub/Sub push in the same project counts as internal
    service_account_email = google_service_account.ticket_fn.email
    environment_variables = {
      GCS_BUCKET = google_storage_bucket.files.name
    }
  }

  depends_on = [google_project_service.apis, google_project_iam_member.build_sa]
}

resource "google_cloud_run_service_iam_member" "push_invokes_ticket_pdf" {
  location = var.region
  service  = google_cloudfunctions2_function.ticket_pdf.service_config[0].service
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.push_invoker.email}"
}

# ── daily-report ──────────────────────────────────────────────────────────

resource "google_service_account" "report_fn" {
  account_id   = "report-fn"
  display_name = "daily-report function: reads bookingdb (read-only), writes reports/"
}

resource "google_storage_bucket_iam_member" "report_fn_writes" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.report_fn.email}"
}

resource "google_secret_manager_secret" "report_db_url" {
  secret_id = "report-database-url"
  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }
  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_version" "report_db_url" {
  secret      = google_secret_manager_secret.report_db_url.id
  secret_data = "postgresql+asyncpg://report_reader:${random_password.db["report"].result}@${local.data_ip}:5432/bookingdb"
}

resource "google_secret_manager_secret_iam_member" "report_fn_db_url" {
  secret_id = google_secret_manager_secret.report_db_url.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.report_fn.email}"
}

resource "google_cloudfunctions2_function" "daily_report" {
  name     = "daily-report"
  location = var.region

  build_config {
    runtime     = "python312"
    entry_point = "generate_report"
    source {
      storage_source {
        bucket = google_storage_bucket.fn_source.name
        object = google_storage_bucket_object.daily_report.name
      }
    }
  }

  service_config {
    available_memory      = "512Mi"
    timeout_seconds       = 120
    max_instance_count    = 1
    min_instance_count    = 0
    ingress_settings      = "ALLOW_INTERNAL_ONLY"
    service_account_email = google_service_account.report_fn.email
    environment_variables = {
      GCS_BUCKET = google_storage_bucket.files.name
    }
    secret_environment_variables {
      key        = "REPORT_DATABASE_URL"
      project_id = var.project_id
      secret     = google_secret_manager_secret.report_db_url.secret_id
      version    = "latest"
    }

    # Direct VPC egress: the function gets an IP in our subnet for private traffic only, so it
    # reaches data-vm:5432 with no Serverless VPC connector (which would bill idle instances).
    direct_vpc_network_interface {
      network    = google_compute_network.vpc.id
      subnetwork = google_compute_subnetwork.main.id
    }
    direct_vpc_egress = "VPC_EGRESS_PRIVATE_RANGES_ONLY"
  }

  depends_on = [
    google_project_service.apis,
    google_project_iam_member.build_sa,
    google_secret_manager_secret_iam_member.report_fn_db_url,
  ]
}

# ── Cloud Scheduler → daily-report ────────────────────────────────────────

resource "google_service_account" "scheduler" {
  account_id   = "report-scheduler"
  display_name = "Cloud Scheduler → daily-report invoker"
}

resource "google_cloud_run_service_iam_member" "scheduler_invokes_report" {
  location = var.region
  service  = google_cloudfunctions2_function.daily_report.service_config[0].service
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.scheduler.email}"
}

resource "google_cloud_scheduler_job" "daily_report" {
  name      = "daily-report"
  region    = var.region
  schedule  = "0 3 * * *"
  time_zone = "Europe/Istanbul"
  paused    = var.report_schedule_paused # cloud-down pauses it while data-vm is stopped

  http_target {
    http_method = "POST"
    uri         = google_cloudfunctions2_function.daily_report.service_config[0].uri
    oidc_token {
      service_account_email = google_service_account.scheduler.email
      audience              = google_cloudfunctions2_function.daily_report.service_config[0].uri
    }
  }

  depends_on = [google_project_service.apis]
}
