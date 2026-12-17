terraform {
  required_version = ">= 1.10"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }

  # Configure a separate GCS remote backend prefix for production state, e.g.:
  # backend "gcs" {
  #   bucket = "isucon2026-tfstate"
  #   prefix = "supervisor/production"
  # }
}

provider "google" {
  project = var.project_id
  region  = var.region
}
