# One private bucket for ticket PDFs (tickets/) and daily reports (reports/).
resource "google_storage_bucket" "files" {
  name                        = "${var.project_id}-files"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true # course data is disposable; destroy must not get stuck

  depends_on = [google_project_service.apis]
}

# booking-service streams files to their owners, so it only needs to read.
resource "google_service_account" "booking" {
  account_id   = "booking-svc"
  display_name = "booking-service (Workload Identity): publish events, read files"
}

resource "google_storage_bucket_iam_member" "booking_reads_files" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.booking.email}"
}

# Workload Identity: the Kubernetes SA flashtix/booking-service may act as booking-svc.
resource "google_service_account_iam_member" "booking_workload_identity" {
  service_account_id = google_service_account.booking.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[flashtix/booking-service]"

  depends_on = [google_container_cluster.flashtix] # the identity pool exists once GKE does
}
