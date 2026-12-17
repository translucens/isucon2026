locals {
  required_apis = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iap.googleapis.com",
    "logging.googleapis.com",
    "networkconnectivity.googleapis.com",
  ])
}

resource "google_project_service" "required" {
  for_each = local.required_apis

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

resource "google_service_account" "instance" {
  account_id   = "isucon2026-instance"
  display_name = "ISUCON 2026 contest instance service account"
  description  = "Shared logging (and optional single-team GCE inspection) service account for contest VMs."

  depends_on = [google_project_service.required]
}

# Multi-team shared projects must NOT grant roles/compute.viewer to contest VMs
# because any contestant could inspect other teams' VM metadata (including
# Router TLS keys and SSH public keys). Opt in only for single-team projects
# that run on-VM envcheck.
resource "google_project_iam_member" "instance_compute_viewer" {
  count = var.enable_instance_compute_viewer ? 1 : 0

  project = var.project_id
  role    = "roles/compute.viewer"
  member  = "serviceAccount:${google_service_account.instance.email}"
}

resource "google_project_iam_member" "instance_log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.instance.email}"
}
