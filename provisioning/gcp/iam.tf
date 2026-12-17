locals {
  required_apis = toset([
    "compute.googleapis.com",
    "iam.googleapis.com",
    "iap.googleapis.com",
    "logging.googleapis.com",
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
  description  = "Shared read-only GCE inspection and logging service account for contest VMs."

  depends_on = [google_project_service.required]
}

resource "google_project_iam_member" "instance_compute_viewer" {
  project = var.project_id
  role    = "roles/compute.viewer"
  member  = "serviceAccount:${google_service_account.instance.email}"
}

resource "google_project_iam_member" "instance_log_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.instance.email}"
}
