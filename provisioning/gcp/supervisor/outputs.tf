output "repository_url" {
  description = "Artifact Registry Docker repository URL for Supervisor images."
  value       = local.repository_url
}

output "egress_public_ips" {
  description = "Static external egress IPv4 addresses used when routing Supervisor workers via Cloud NAT."
  value       = local.egress_public_ips
}

output "service_account_email" {
  description = "Service account email used by Supervisor worker VMs."
  value       = google_service_account.worker.email
}

output "network" {
  description = "VPC network ID attached to Supervisor worker VMs."
  value       = local.network
}

output "subnetwork" {
  description = "Subnetwork ID attached to Supervisor worker VMs."
  value       = local.subnetwork
}

output "instance_group_manager_names" {
  description = "Map of pool key to Regional Managed Instance Group name."
  value       = { for k, m in module.supervisor_pool : k => m.instance_group_manager_name }
}

output "instance_group_manager_ids" {
  description = "Map of pool key to Regional Managed Instance Group ID."
  value       = { for k, m in module.supervisor_pool : k => m.instance_group_manager_id }
}
