output "repository_url" {
  description = "Production Artifact Registry Docker repository URL (null if create_artifact_registry is false)."
  value       = local.repository_url
}

output "subnetwork" {
  description = "Dedicated production Supervisor pool subnetwork ID."
  value       = google_compute_subnetwork.pool.id
}

output "instance_group_manager_name" {
  description = "Name of the production Supervisor Regional Managed Instance Group."
  value       = module.supervisor_pool.instance_group_manager_name
}

output "instance_group_manager_id" {
  description = "ID of the production Supervisor Regional Managed Instance Group."
  value       = module.supervisor_pool.instance_group_manager_id
}

output "service_account_email" {
  description = "Service account email used by production Supervisor worker VMs."
  value       = module.supervisor_pool.service_account_email
}

output "egress_public_ips" {
  description = "Static NAT egress IPv4 addresses (empty when assign_public_ip = true)."
  value       = local.create_nat ? [google_compute_address.egress[0].address] : []
}
