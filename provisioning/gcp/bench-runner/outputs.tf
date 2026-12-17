output "infra" {
  description = "Structured infrastructure metadata consumed by run.sh."
  value = {
    project_id            = var.project_id
    region                = var.region
    name                  = local.full_name
    bucket                = google_storage_bucket.results.name
    repository_url        = local.repository_url
    repository_id         = google_artifact_registry_repository.images.repository_id
    job_name              = google_cloud_run_v2_job.bench.name
    service_account_email = google_service_account.runner.email
    network               = local.network
    subnetwork            = local.subnetwork
    egress_public_ips     = local.egress_public_ips
  }
}

output "bucket" {
  description = "GCS bucket storing benchmark assets, runs/, and host-stats/."
  value       = google_storage_bucket.results.name
}

output "repository_url" {
  description = "Artifact Registry Docker repository URL."
  value       = local.repository_url
}

output "job_name" {
  description = "Cloud Run v2 Job name."
  value       = google_cloud_run_v2_job.bench.name
}

output "service_account_email" {
  description = "Runtime service account email for the Cloud Run v2 Job."
  value       = google_service_account.runner.email
}

output "egress_public_ips" {
  description = "Static external egress IPv4 addresses used by the bench-runner Cloud Run Job."
  value       = local.egress_public_ips
}
