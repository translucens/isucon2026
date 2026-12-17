terraform {
  required_version = ">= 1.10.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # For shared team deployments, configure a versioned GCS state bucket and
  # switch to the GCS backend:
  #
  # backend "gcs" {
  #   bucket = "isucon2026-terraform-state"
  #   prefix = "contest"
  # }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}
