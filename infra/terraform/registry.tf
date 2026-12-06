# Container images, tagged with the git short SHA by `make images`.
resource "google_artifact_registry_repository" "images" {
  repository_id = "flashtix"
  location      = var.region
  format        = "DOCKER"

  # Storage beyond 0.5 GB is billed: keep the 5 newest versions of each image, delete
  # anything older than a day that is not among them.
  cleanup_policy_dry_run = false
  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 5
    }
  }
  cleanup_policies {
    id     = "delete-old"
    action = "DELETE"
    condition {
      tag_state  = "ANY"
      older_than = "86400s"
    }
  }

  depends_on = [google_project_service.apis]
}
