locals {
  app_secret_bindings = merge([
    for workload, keys in local.workload_secret_keys : {
      for key in keys : "${workload}/${key}" => {
        workload   = workload
        secret_key = key
      }
    }
  ]...)
}

# Dedicated least-privilege service account per portal workload.
resource "google_service_account" "workloads" {
  for_each = local.workloads

  project      = var.project_id
  account_id   = "${var.name}-${each.key}"
  display_name = "${var.name} ${each.key} workload"

  depends_on = [google_project_service.apis]
}

# All 5 workloads access the DB password secret.
resource "google_secret_manager_secret_iam_member" "db_password" {
  for_each = local.workloads

  project   = var.project_id
  secret_id = google_secret_manager_secret.db_password.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.workloads[each.key].email}"
}

# Per-key application secret access respecting strict service isolation
# (migrate gets none; ISUXPORTAL_DISCORD_BOT_TOKEN goes only to worker and enabled bot).
resource "google_secret_manager_secret_iam_member" "application" {
  for_each = local.app_secret_bindings

  project   = var.project_id
  secret_id = google_secret_manager_secret.application[each.value.secret_key].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.workloads[each.value.workload].email}"
}

# Admin SSH private key is restricted strictly to portal and worker.
resource "google_secret_manager_secret_iam_member" "admin_ssh_key" {
  for_each = toset(["portal", "worker"])

  project   = var.project_id
  secret_id = google_secret_manager_secret.admin_ssh_key.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.workloads[each.key].email}"
}

# Portal needs self-signing permission (IAM SignBlob) to mint GCS V4 Signed PUT URLs on Cloud Run.
resource "google_service_account_iam_member" "portal_token_creator" {
  service_account_id = google_service_account.workloads["portal"].name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${google_service_account.workloads["portal"].email}"
}

# Portal can upload avatars only under the avatars/ prefix.
resource "google_storage_bucket_iam_member" "portal_avatar_upload" {
  bucket = google_storage_bucket.avatars.name
  role   = "roles/storage.objectCreator"
  member = "serviceAccount:${google_service_account.workloads["portal"].email}"

  condition {
    title       = "avatars-upload-prefix-only"
    description = "Allow portal to upload objects only under avatars/"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.avatars.name}/objects/avatars/\")"
  }
}

# Worker discovers contestant and router GCE instances across zones.
resource "google_project_iam_member" "worker_compute_viewer" {
  project = var.project_id
  role    = "roles/compute.viewer"
  member  = "serviceAccount:${google_service_account.workloads["worker"].email}"
}

# Migrate / import-registration can read ONLY rehearsal/*/snapshot.json objects,
# never raw backups or infra.json.
resource "google_storage_bucket_iam_member" "migrate_rehearsal_snapshot_read" {
  count = var.enable_rehearsal_bucket_read ? 1 : 0

  bucket = google_storage_bucket.config.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.workloads["migrate"].email}"

  condition {
    title       = "rehearsal-snapshot-only"
    description = "Allow migrate to read only rehearsal/<run>/snapshot.json objects"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.config.name}/objects/rehearsal/\") && resource.name.endsWith(\"/snapshot.json\")"
  }
}

# GCE COS MIG services pull container images from Artifact Registry and read their own release pointer.
resource "google_artifact_registry_repository_iam_member" "mig_image_reader" {
  for_each = local.mig_services

  project    = var.project_id
  location   = var.region
  repository = google_artifact_registry_repository.portal.repository_id
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.workloads[each.key].email}"
}

resource "google_storage_bucket_iam_member" "mig_release_pointer_read" {
  for_each = local.mig_services

  bucket = google_storage_bucket.config.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.workloads[each.key].email}"

  condition {
    title       = "${each.key}-release-pointer-only"
    description = "Allow ${each.key} MIG instances to read only releases/${each.key}.json"
    expression  = "resource.name == \"projects/_/buckets/${google_storage_bucket.config.name}/objects/releases/${each.key}.json\""
  }
}

# Logging and metrics permissions for all workloads.
resource "google_project_iam_member" "workload_log_writer" {
  for_each = local.workloads

  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.workloads[each.key].email}"
}

resource "google_project_iam_member" "workload_metric_writer" {
  for_each = toset(["portal", "worker", "notifyloop", "bot"])

  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.workloads[each.key].email}"
}

# --- GitHub Actions Workload Identity Federation (CI Deploy) ---

resource "google_iam_workload_identity_pool" "github" {
  project                   = var.project_id
  workload_identity_pool_id = "${var.name}-github"
  display_name              = "${var.name} GitHub Actions"
  description               = "OIDC Workload Identity Pool for GitHub Actions deployments"

  depends_on = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = var.project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-actions"
  display_name                       = "GitHub Actions OIDC"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  attribute_mapping = {
    "google.subject"        = "assertion.sub"
    "attribute.repository"  = "assertion.repository"
    "attribute.environment" = "assertion.environment"
  }

  attribute_condition = "assertion.repository == \"${var.github_repository}\" && assertion.environment == \"${var.github_environment}\""
}

resource "google_service_account" "github_deploy" {
  project      = var.project_id
  account_id   = "${var.name}-ci-deploy"
  display_name = "${var.name} GitHub Actions deploy"

  depends_on = [google_project_service.apis]
}

resource "google_service_account_iam_member" "github_deploy_wif" {
  service_account_id = google_service_account.github_deploy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/repo:${var.github_repository}:environment:${var.github_environment}"
}

# CI deploy permissions: push immutable images, read infra.json, write releases/*.json,
# update/run Cloud Run portal & migrate, roll GCE MIGs. NEVER granted Secret Manager access.
resource "google_artifact_registry_repository_iam_member" "github_deploy_ar_writer" {
  project    = var.project_id
  location   = var.region
  repository = google_artifact_registry_repository.portal.repository_id
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.github_deploy.email}"
}

resource "google_storage_bucket_iam_member" "github_deploy_infra_read" {
  bucket = google_storage_bucket.config.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.github_deploy.email}"

  condition {
    title       = "infra-json-read-only"
    description = "Allow CI deploy to read only infra.json from the config bucket"
    expression  = "resource.name == \"projects/_/buckets/${google_storage_bucket.config.name}/objects/infra.json\""
  }
}

resource "google_storage_bucket_iam_member" "github_deploy_releases_write" {
  bucket = google_storage_bucket.config.name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.github_deploy.email}"

  condition {
    title       = "releases-prefix-write-only"
    description = "Allow CI deploy to write release pointers only under releases/"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.config.name}/objects/releases/\")"
  }
}

resource "google_project_iam_member" "github_deploy_run_developer" {
  project = var.project_id
  role    = "roles/run.developer"
  member  = "serviceAccount:${google_service_account.github_deploy.email}"
}

resource "google_project_iam_member" "github_deploy_compute_admin" {
  project = var.project_id
  role    = "roles/compute.instanceAdmin.v1"
  member  = "serviceAccount:${google_service_account.github_deploy.email}"
}

resource "google_service_account_iam_member" "github_deploy_act_as_workloads" {
  for_each = local.workloads

  service_account_id = google_service_account.workloads[each.key].name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.github_deploy.email}"
}
