terraform {
  required_version = ">= 1.9"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.6"
    }
  }

  # Shared state for both teammates. The bucket is created once by
  # scripts/gcp-setup.sh (it must exist before Terraform can use it).
  # Pass the bucket at init time: terraform init -backend-config="bucket=<project>-tfstate"
  backend "gcs" {
    prefix = "flashtix"
  }
}
