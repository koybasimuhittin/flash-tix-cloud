# GKE Standard, zonal (Autopilot is not allowed by the course). The zonal cluster's management
# fee is covered by the GKE free-tier credit; we pay only for the nodes.
resource "google_service_account" "gke_nodes" {
  account_id   = "gke-nodes"
  display_name = "GKE nodes: pull images, write logs and metrics"
}

resource "google_project_iam_member" "gke_nodes" {
  for_each = toset([
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/monitoring.viewer",
    "roles/stackdriver.resourceMetadata.writer",
    "roles/artifactregistry.reader",
  ])

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.gke_nodes.email}"
}

resource "google_container_cluster" "flashtix" {
  name     = "flashtix"
  location = var.zone # zonal: one control plane, covered by the free-tier credit

  # We manage our own node pool below; the default one is removed right after creation.
  remove_default_node_pool = true
  initial_node_count       = 1

  network         = google_compute_network.vpc.id
  subnetwork      = google_compute_subnetwork.main.id
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # Nodes get no external IPs (cheaper, not addressable); they pull images through Private
  # Google Access and reach the internet through Cloud NAT. The API endpoint stays public so
  # kubectl works from a laptop.
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
  }

  release_channel {
    channel = "REGULAR" # never EXTENDED, which adds a fee
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  # Keep log and metric volume (and cost) down: no managed Prometheus, no control-plane logs.
  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS"]
  }
  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS"]
    managed_prometheus {
      enabled = false
    }
  }

  deletion_protection = false # cloud-down / destroy must be able to remove it

  depends_on = [google_project_service.apis]
}

resource "google_container_node_pool" "main" {
  name     = "main"
  cluster  = google_container_cluster.flashtix.id
  location = var.zone

  initial_node_count = var.gke_min_nodes

  # Cluster Autoscaler. Max 6 (var.gke_max_nodes): 6 nodes x 2 + data-vm 2 + Locust VM 2 = 16 vCPUs,
  # inside the E2_CPUS quota of 24. It adds a node only for pods that do not fit by their CPU
  # requests, so the HPA maximums decide how many nodes a run can reach.
  # Turned off while the stack is down: otherwise the autoscaler sees the
  # now-Pending pods and starts a node again right after cloud-down resizes to 0.
  dynamic "autoscaling" {
    for_each = var.stack_up ? [1] : []
    content {
      min_node_count = var.gke_min_nodes
      max_node_count = var.gke_max_nodes
    }
  }

  management {
    auto_repair  = true
    auto_upgrade = true
  }

  node_config {
    machine_type    = "e2-standard-2"
    disk_type       = "pd-standard"
    disk_size_gb    = 30
    service_account = google_service_account.gke_nodes.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    tags            = ["gke-node"]

    workload_metadata_config {
      mode = "GKE_METADATA" # pods get Workload Identity instead of the node's credentials
    }

    shielded_instance_config {
      enable_secure_boot = true
    }
  }

  lifecycle {
    # cloud-down / cloud-up resize the pool outside Terraform.
    ignore_changes = [initial_node_count, node_count]
  }
}
