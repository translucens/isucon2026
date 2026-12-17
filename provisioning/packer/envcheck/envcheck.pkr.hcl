packer {
  required_version = "= 1.15.4"
  required_plugins {
    googlecompute = {
      source  = "github.com/hashicorp/googlecompute"
      version = ">= 1.1.6"
    }
  }
}

variable "project_id" {
  type        = string
  default     = ""
  description = "GCP project ID for building and storing Compute Engine images (pass -var project_id=... or set PKR_VAR_project_id)."

  validation {
    condition     = trimspace(var.project_id) != ""
    error_message = "The project_id variable must be non-empty (pass -var project_id=... or set PKR_VAR_project_id)."
  }
}

variable "zone" {
  type        = string
  default     = "asia-northeast1-a"
  description = "GCP zone for the temporary build instance."
}

variable "network" {
  type        = string
  default     = "default"
  description = "VPC network for the temporary build instance."
}

variable "subnetwork" {
  type        = string
  default     = ""
  description = "VPC subnetwork for the temporary build instance. Optional when using the default auto-mode VPC."
}

variable "use_iap" {
  type        = bool
  default     = true
  description = "Tunnel SSH through Cloud Identity-Aware Proxy (IAP)."
}

variable "omit_external_ip" {
  type        = bool
  default     = false
  description = "Omit an external IP on the temporary build instance."
}

variable "machine_type" {
  type        = string
  default     = "c4-highcpu-2"
  description = "GCE machine type for building the envcheck image."
}

variable "disk_type" {
  type        = string
  default     = "hyperdisk-balanced"
  description = "GCE boot disk type for the temporary build instance."
}

locals {
  timestamp = formatdate("YYYYMMDD-hhmm", timestamp())
}

source "googlecompute" "ubuntu" {
  project_id              = var.project_id
  zone                    = var.zone
  network                 = var.network != "" ? var.network : null
  subnetwork              = var.subnetwork != "" ? var.subnetwork : null
  use_iap                 = var.use_iap
  omit_external_ip        = var.omit_external_ip
  source_image_family     = "ubuntu-2404-lts-amd64"
  source_image_project_id = ["ubuntu-os-cloud"]
  ssh_username            = "ubuntu"
}

build {
  name = "envcheck"

  source "googlecompute.ubuntu" {
    name         = "envcheck"
    image_name   = "isucon2026-envcheck-${local.timestamp}"
    image_family = "isucon2026-envcheck"
    machine_type = var.machine_type
    disk_size    = 10
    disk_type    = var.disk_type
    image_labels = {
      project = "isucon2026"
      role    = "envcheck"
    }
  }

  provisioner "file" {
    source      = "${path.root}/../../../portal/bin/isucon-env-checker"
    destination = "/tmp/isucon-env-checker"
  }

  provisioner "file" {
    source      = "${path.root}/isucon-env-checker.service"
    destination = "/tmp/isucon-env-checker.service"
  }

  provisioner "shell" {
    script = "${path.root}/install.sh"
  }
}
