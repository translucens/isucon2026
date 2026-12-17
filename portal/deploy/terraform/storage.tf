resource "google_artifact_registry_repository" "portal" {
  project       = var.project_id
  location      = var.region
  repository_id = var.name
  description   = "Immutable container images for ${var.name} portal workloads"
  format        = "DOCKER"

  docker_config {
    immutable_tags = true
  }

  depends_on = [google_project_service.apis]
}

resource "google_storage_bucket" "avatars" {
  name                        = "${var.project_id}-${var.name}-avatars"
  project                     = var.project_id
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "inherited"
  force_destroy               = false

  versioning {
    enabled = true
  }

  cors {
    origin          = ["https://${var.domain_name}"]
    method          = ["PUT", "GET", "HEAD"]
    response_header = ["Content-Type", "ETag", "x-goog-resumable"]
    max_age_seconds = 600
  }

  depends_on = [google_project_service.apis]
}

resource "google_storage_bucket_iam_member" "avatars_public_read" {
  bucket = google_storage_bucket.avatars.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"

  condition {
    title       = "avatars-prefix-only"
    description = "Allow public read access only for objects under the avatars/ prefix"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.avatars.name}/objects/avatars/\")"
  }
}

resource "google_storage_bucket" "config" {
  name                        = "${var.project_id}-${var.name}-config"
  project                     = var.project_id
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false

  versioning {
    enabled = true
  }

  depends_on = [google_project_service.apis]
}

# Non-secret deployment metadata consumed by deploy.sh without needing Terraform state access.
resource "google_storage_bucket_object" "infra_json" {
  name         = "infra.json"
  bucket       = google_storage_bucket.config.name
  content_type = "application/json"
  content      = jsonencode(local.infra_config)
}
