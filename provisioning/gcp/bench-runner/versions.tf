terraform {
  required_version = ">= 1.10"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Configure a GCS remote backend for shared state, e.g.:
  # backend "gcs" {
  #   bucket = "isucon2026-tfstate"
  #   prefix = "bench-runner/dev"
  # }
}

provider "google" {
  project = var.project_id
  region  = var.region
}
