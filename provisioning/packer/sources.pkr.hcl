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
