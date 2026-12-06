# booking.confirmed → topic → push subscription (OIDC, retries, dead letters) → ticket-pdf.
resource "google_pubsub_topic" "booking_confirmed" {
  name       = "booking-confirmed"
  depends_on = [google_project_service.apis]
}

resource "google_pubsub_topic" "booking_confirmed_dlq" {
  name       = "booking-confirmed-dlq"
  depends_on = [google_project_service.apis]
}

# Lets us look at dead letters: gcloud pubsub subscriptions pull booking-confirmed-dlq-inspect
resource "google_pubsub_subscription" "dlq_inspect" {
  name                       = "booking-confirmed-dlq-inspect"
  topic                      = google_pubsub_topic.booking_confirmed_dlq.id
  message_retention_duration = "604800s"
}

# Identity Pub/Sub uses to sign the OIDC token it sends with each push.
resource "google_service_account" "push_invoker" {
  account_id   = "push-invoker"
  display_name = "Pub/Sub push → ticket-pdf invoker"
}

resource "google_pubsub_subscription" "ticket_pdf" {
  name                 = "booking-confirmed-ticket-pdf"
  topic                = google_pubsub_topic.booking_confirmed.id
  ack_deadline_seconds = 60

  push_config {
    push_endpoint = google_cloudfunctions2_function.ticket_pdf.service_config[0].uri
    oidc_token {
      service_account_email = google_service_account.push_invoker.email
      audience              = google_cloudfunctions2_function.ticket_pdf.service_config[0].uri
    }
  }

  retry_policy {
    minimum_backoff = "10s"
    maximum_backoff = "600s"
  }

  dead_letter_policy {
    dead_letter_topic     = google_pubsub_topic.booking_confirmed_dlq.id
    max_delivery_attempts = 5
  }
}

# The Pub/Sub service agent forwards dead letters: publisher on the DLQ, subscriber on the source.
locals {
  pubsub_agent = "serviceAccount:service-${data.google_project.this.number}@gcp-sa-pubsub.iam.gserviceaccount.com"
}

resource "google_pubsub_topic_iam_member" "dlq_publisher" {
  topic  = google_pubsub_topic.booking_confirmed_dlq.name
  role   = "roles/pubsub.publisher"
  member = local.pubsub_agent
}

resource "google_pubsub_subscription_iam_member" "dlq_subscriber" {
  subscription = google_pubsub_subscription.ticket_pdf.name
  role         = "roles/pubsub.subscriber"
  member       = local.pubsub_agent
}

# booking-service (Workload Identity) may publish to the topic, nothing else.
resource "google_pubsub_topic_iam_member" "booking_publisher" {
  topic  = google_pubsub_topic.booking_confirmed.name
  role   = "roles/pubsub.publisher"
  member = "serviceAccount:${google_service_account.booking.email}"
}
