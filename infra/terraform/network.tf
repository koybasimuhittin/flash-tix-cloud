# One VPC for everything: GKE nodes and pods, the data VM, the Locust VM, and the report
# function's Direct VPC egress.
resource "google_compute_network" "vpc" {
  name                    = "flashtix-vpc"
  auto_create_subnetworks = false
  depends_on              = [google_project_service.apis]
}

resource "google_compute_subnetwork" "main" {
  name          = "flashtix-${var.region}"
  region        = var.region
  network       = google_compute_network.vpc.id
  ip_cidr_range = var.subnet_cidr

  # GKE VPC-native ranges: pod IPs stay routable inside the VPC (the data VM sees them).
  secondary_ip_range {
    range_name    = "pods"
    ip_cidr_range = var.pods_cidr
  }
  secondary_ip_range {
    range_name    = "services"
    ip_cidr_range = var.services_cidr
  }

  # Machines without external IPs still reach Google APIs (Artifact Registry, GCS, Pub/Sub).
  private_ip_google_access = true
}

# Outbound internet for machines without external IPs (apt on the data VM, Locust).
resource "google_compute_router" "router" {
  name    = "flashtix-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "nat" {
  name                               = "flashtix-nat"
  region                             = var.region
  router                             = google_compute_router.router.name
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"

  log_config {
    enable = false # NAT logs are billed log volume we don't need
    filter = "ERRORS_ONLY"
  }
}

# Postgres and Redis only from inside the VPC: nodes/VMs/function egress (subnet) and pods.
resource "google_compute_firewall" "data_from_vpc" {
  name          = "flashtix-data-from-vpc"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  source_ranges = [var.subnet_cidr, var.pods_cidr]
  target_tags   = ["data-vm"]

  allow {
    protocol = "tcp"
    ports    = ["5432", "6379"]
  }
}

# SSH only through Identity-Aware Proxy (gcloud compute ssh --tunnel-through-iap).
resource "google_compute_firewall" "ssh_from_iap" {
  name          = "flashtix-ssh-from-iap"
  network       = google_compute_network.vpc.id
  direction     = "INGRESS"
  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["data-vm", "locust"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}
