# Locust load generator: ONE Spot e2-standard-2 in the same zone, created only for test runs
# (make loadtest-vm / make loadtest-vm-down). Master and workers run on it together
# (locust --processes), because the Free Trial's 8-vCPU cap leaves room for exactly one
# 2-vCPU VM next to 2 GKE nodes and data-vm.
resource "google_compute_instance" "locust" {
  count = var.locust_vm && var.stack_up ? 1 : 0

  name         = "locust"
  zone         = var.zone
  machine_type = "e2-standard-2"
  tags         = ["locust"]

  boot_disk {
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 10
      type  = "pd-standard"
    }
  }

  network_interface {
    subnetwork = google_compute_subnetwork.main.id
    # An ephemeral external IP: Locust reaches the load balancer directly instead of through
    # Cloud NAT, whose per-VM port limit would cap the number of open connections.
    access_config {}
  }

  scheduling {
    provisioning_model          = "SPOT"
    preemptible                 = true
    automatic_restart           = false
    instance_termination_action = "STOP" # a preempted run is discarded and repeated
  }

  metadata = {
    enable-oslogin = "TRUE"
    startup-script = <<-SH
      #!/usr/bin/env bash
      set -euo pipefail
      if [ ! -x /opt/locust/bin/locust ]; then
        apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -yq python3-venv
        python3 -m venv /opt/locust
        /opt/locust/bin/pip install -q locust==${var.locust_version}
      fi
      echo "locust ready"
    SH
  }

  shielded_instance_config {
    enable_secure_boot = true
  }
}
