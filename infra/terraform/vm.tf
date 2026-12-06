# data-vm: PostgreSQL 16 + Redis 7, private IP only (the VM role of the course requirements).
resource "google_service_account" "data_vm" {
  account_id   = "data-vm"
  display_name = "data-vm: reads its passwords, writes logs and metrics"
}

resource "google_secret_manager_secret_iam_member" "data_vm_env" {
  secret_id = google_secret_manager_secret.data_vm_env.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.data_vm.email}"
}

resource "google_project_iam_member" "data_vm" {
  for_each = toset(["roles/logging.logWriter", "roles/monitoring.metricWriter"])

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.data_vm.email}"
}

# A fixed internal IP (free) so service config doesn't change between cloud-down/up.
resource "google_compute_address" "data_vm" {
  name         = "data-vm-internal"
  region       = var.region
  subnetwork   = google_compute_subnetwork.main.id
  address_type = "INTERNAL"
  address      = cidrhost(var.subnet_cidr, 10)
}

resource "google_compute_instance" "data_vm" {
  name         = "data-vm"
  zone         = var.zone
  machine_type = var.data_vm_machine_type
  tags         = ["data-vm"]

  # Lets Terraform change the machine type (e2-medium for dev, e2-standard-2 for load tests).
  allow_stopping_for_update = true

  # make cloud-down stops the VM (the disk and the data stay; only the disk is billed).
  desired_status = var.stack_up ? "RUNNING" : "TERMINATED"

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64" # ships PostgreSQL 16 and Redis 7
      size  = var.data_vm_disk_gb
      type  = "pd-standard"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.main.id
    network_ip = google_compute_address.data_vm.address
    # No access_config block = no external IP. Outbound goes through Cloud NAT.
  }

  # The startup script runs on every boot and is idempotent: install once, then (re)apply the
  # config and the database roles. It reads its passwords from Secret Manager.
  metadata = {
    startup-script  = file("${path.module}/scripts/data-vm-startup.sh")
    init-databases  = file("${path.module}/../postgres/init-databases.sh")
    secret-name     = google_secret_manager_secret.data_vm_env.secret_id
    allowed-ranges  = "${var.subnet_cidr} ${var.pods_cidr}"
    redis-maxmemory = var.redis_maxmemory
    enable-oslogin  = "TRUE"
  }

  service_account {
    email  = google_service_account.data_vm.email
    scopes = ["cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot = true
  }

  depends_on = [
    google_compute_router_nat.nat, # apt needs outbound internet on first boot
    google_secret_manager_secret_version.data_vm_env,
    google_secret_manager_secret_iam_member.data_vm_env,
  ]
}
