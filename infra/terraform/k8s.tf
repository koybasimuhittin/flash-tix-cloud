# Renders the GKE overlay's inputs into infra/k8s/overlays/gke/generated/ (gitignored).
# `make deploy` builds the overlay and applies it.
locals {
  k8s_generated = "${path.module}/../k8s/overlays/gke/generated"
  data_ip       = google_compute_address.data_vm.address
  svc_dns       = "flashtix.svc.cluster.local"
}

# RS256 key pair: auth-service signs JWTs, every service verifies them.
resource "tls_private_key" "jwt" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "random_password" "organizer" {
  length  = 24
  special = false
}

resource "local_file" "k8s_config" {
  filename        = "${local.k8s_generated}/config.env"
  file_permission = "0644"
  content         = <<-EOT
    LOG_LEVEL=INFO
    JWT_PUBLIC_KEY_PATH=/secrets/jwt_public.pem
    JWT_PRIVATE_KEY_PATH=/secrets/jwt_private.pem
    BOOTSTRAP_ORGANIZER_EMAIL=${var.organizer_email}
    BOOTSTRAP_ORGANIZER_NAME=Demo Organizer
    CATALOG_URL=http://catalog-service:8000
    CATALOG_CACHE_ENABLED=${var.catalog_cache_enabled}
    CATALOG_CACHE_TTL_SECONDS=30
    HOLD_TTL_SECONDS=600
    MAX_SEATS_PER_BOOKING=6
    MOCK_PAYMENT_LATENCY_MS=${var.mock_payment_latency_ms}
    EVENT_BACKEND=${var.event_backend}
    PUBSUB_TOPIC=${var.event_backend == "pubsub" ? "projects/${var.project_id}/topics/booking-confirmed" : ""}
    STORAGE_BACKEND=gcs
    GCS_BUCKET=${google_storage_bucket.files.name}
    GATEWAY_RESOLVER=${var.kube_dns_ip}
    GATEWAY_AUTH_UPSTREAM=${var.monolith ? "monolith" : "auth-service"}.${local.svc_dns}:8000
    GATEWAY_CATALOG_UPSTREAM=${var.monolith ? "monolith" : "catalog-service"}.${local.svc_dns}:8000
    GATEWAY_BOOKING_UPSTREAM=${var.monolith ? "monolith" : "booking-service"}.${local.svc_dns}:8000
    GATEWAY_FRONTEND_UPSTREAM=frontend.${local.svc_dns}:80
    GATEWAY_ACCESS_LOG=${var.gateway_access_log}
    BOOKING_RATE_LIMIT=${var.booking_rate_limit}
    BOOKING_RATE_BURST=10
  EOT
}

resource "local_sensitive_file" "k8s_secrets" {
  filename        = "${local.k8s_generated}/secrets.env"
  file_permission = "0600"
  content         = <<-EOT
    AUTH_DATABASE_URL=postgresql+asyncpg://auth_user:${random_password.db["auth"].result}@${local.data_ip}:5432/authdb
    CATALOG_DATABASE_URL=postgresql+asyncpg://catalog_user:${random_password.db["catalog"].result}@${local.data_ip}:5432/catalogdb
    BOOKING_DATABASE_URL=postgresql+asyncpg://booking_user:${random_password.db["booking"].result}@${local.data_ip}:5432/bookingdb
    REDIS_URL=redis://:${random_password.db["redis"].result}@${local.data_ip}:6379/0
    BOOTSTRAP_ORGANIZER_PASSWORD=${random_password.organizer.result}
  EOT
}

# JSON patch applied to every HPA (experiment E2: 50 / 70 / 90 %). One copy per overlay:
# kustomize only reads files inside an overlay's own directory.
resource "local_file" "k8s_hpa_target" {
  for_each = toset(["gke", "gke-monolith"])

  filename        = "${path.module}/../k8s/overlays/${each.key}/generated/hpa-target.yaml"
  file_permission = "0644"
  content         = <<-EOT
    - op: replace
      path: /spec/metrics/0/resource/target/averageUtilization
      value: ${var.hpa_cpu_target}
  EOT
}

# Experiment E8: without startup + readiness probes a new API pod gets traffic as soon as its
# container starts. With probes on, the patch is a no-op "test" (kustomize needs a patch file).
locals {
  probes_on  = <<-EOT
    - op: test
      path: /kind
      value: Deployment
  EOT
  probes_off = <<-EOT
    - op: remove
      path: /spec/template/spec/containers/0/startupProbe
    - op: remove
      path: /spec/template/spec/containers/0/readinessProbe
  EOT
}

resource "local_file" "k8s_probes" {
  for_each = toset(["gke", "gke-monolith"])

  filename        = "${path.module}/../k8s/overlays/${each.key}/generated/probes.yaml"
  file_permission = "0644"
  content         = var.readiness_probes ? local.probes_on : local.probes_off
}

resource "local_sensitive_file" "jwt_private" {
  filename        = "${local.k8s_generated}/jwt_private.pem"
  file_permission = "0600"
  content         = tls_private_key.jwt.private_key_pem_pkcs8
}

resource "local_file" "jwt_public" {
  filename        = "${local.k8s_generated}/jwt_public.pem"
  file_permission = "0644"
  content         = tls_private_key.jwt.public_key_pem
}

# For scripts run from a laptop against the load balancer (make seed / smoke with FLASHTIX_URL).
resource "local_sensitive_file" "cloud_client_env" {
  filename        = "${path.module}/../../.env.cloud-client"
  file_permission = "0600"
  content         = <<-EOT
    BOOTSTRAP_ORGANIZER_EMAIL=${var.organizer_email}
    BOOTSTRAP_ORGANIZER_PASSWORD=${random_password.organizer.result}
  EOT
}
