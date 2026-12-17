output "url" {
  description = "Public HTTPS URL of the portal."
  value       = "https://${var.domain_name}"
}

output "load_balancer_ip" {
  description = "Regional External Application Load Balancer static IPv4 address."
  value       = google_compute_address.portal.address
}

output "ssl_certificate_id" {
  description = "Regional SSL certificate or Certificate Manager certificate resource ID attached to the HTTPS proxy."
  value       = local.ssl_certificate_id
}

output "dns_authorization_record" {
  description = "DNS authorization record required to validate the regional Google-managed Certificate Manager certificate (created automatically in Cloud DNS when dns_management is \"cloud_dns\"; configure out-of-band when \"external\"). Null when existing_certificate_id is set."
  value       = try(google_certificate_manager_dns_authorization.portal[0].dns_resource_record[0], null)
}

output "artifact_registry_repository" {
  description = "Full Artifact Registry image repository path (push immutable digest tags here)."
  value       = local.repository_url
}

output "portal_config_uri" {
  description = "GCS URI of infra.json consumed by portal/deploy/deploy.sh (PORTAL_CONFIG_URI)."
  value       = "gs://${google_storage_bucket.config.name}/${google_storage_bucket_object.infra_json.name}"
}

output "avatars_bucket_name" {
  description = "Public GCS bucket storing contestant and team avatars."
  value       = google_storage_bucket.avatars.name
}

output "config_bucket_name" {
  description = "Private GCS bucket storing infra.json, release pointers, and rehearsal snapshots."
  value       = google_storage_bucket.config.name
}

output "vpc_id" {
  description = "Dedicated portal VPC ID."
  value       = google_compute_network.portal.id
}

output "subnet_id" {
  description = "Portal regional subnetwork ID."
  value       = google_compute_subnetwork.portal.id
}

output "proxy_only_subnet_id" {
  description = "Regional proxy-only subnetwork ID for the External Application Load Balancer."
  value       = google_compute_subnetwork.proxy_only.id
}

output "nat_public_ips" {
  description = "Static external IP addresses used by Cloud NAT for worker SSH and outbound egress."
  value       = [for ip in google_compute_address.nat : ip.address]
}

output "database_connection_name" {
  description = "Cloud SQL instance connection name."
  value       = google_sql_database_instance.portal.connection_name
}

output "database_private_ip" {
  description = "Cloud SQL PostgreSQL private IP address."
  value       = google_sql_database_instance.portal.private_ip_address
}

output "redis_host" {
  description = "Memorystore for Redis private host address."
  value       = google_redis_instance.portal.host
}

output "redis_port" {
  description = "Memorystore for Redis port."
  value       = google_redis_instance.portal.port
}

output "application_secret_ids" {
  description = "Map of application environment variable names to Google Secret Manager secret IDs (no secret values)."
  value       = { for k, s in google_secret_manager_secret.application : k => s.secret_id }
}

output "admin_ssh_key_secret_id" {
  description = "Google Secret Manager secret ID for the environment-specific admin SSH private key."
  value       = google_secret_manager_secret.admin_ssh_key.secret_id
}

output "database_password_secret_id" {
  description = "Google Secret Manager secret ID for the Cloud SQL application user password."
  value       = google_secret_manager_secret.db_password.secret_id
}

output "workload_service_accounts" {
  description = "Map of workload names to dedicated service account emails."
  value       = { for k, sa in google_service_account.workloads : k => sa.email }
}

output "github_wif_provider" {
  description = "Full Workload Identity Provider resource name for google-github-actions/auth."
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "github_deploy_service_account" {
  description = "Service account email impersonated by GitHub Actions deployments."
  value       = google_service_account.github_deploy.email
}

output "portal_service_name" {
  description = "Cloud Run v2 service name for portal."
  value       = google_cloud_run_v2_service.portal.name
}

output "migrate_job_name" {
  description = "Cloud Run v2 job name for migrate."
  value       = google_cloud_run_v2_job.migrate.name
}

output "mig_names" {
  description = "Map of GCE COS Regional MIG names for background services."
  value       = { for k, m in google_compute_region_instance_group_manager.services : k => m.name }
}

output "notification_channels" {
  description = "Cloud Monitoring notification channels attached to alert policies."
  value       = local.notification_channels
}
