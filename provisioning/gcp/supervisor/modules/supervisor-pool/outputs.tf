output "instance_group_manager_id" {
  description = "Self link / ID of the Supervisor Regional Managed Instance Group."
  value       = google_compute_region_instance_group_manager.pool.id
}

output "instance_group_manager_name" {
  description = "Name of the Supervisor Regional Managed Instance Group."
  value       = google_compute_region_instance_group_manager.pool.name
}

output "instance_template_id" {
  description = "ID of the active Supervisor instance template."
  value       = google_compute_instance_template.worker.id
}

output "service_account_email" {
  description = "Service account email used by Supervisor worker VMs."
  value       = local.service_account_email
}

output "cloud_init_rendered" {
  description = "Rendered COS cloud-init configuration (contains Secret Manager secret IDs only, never secret values)."
  value       = local.cloud_init
}
