output "vpc_public_id" {
  description = "Resource ID of the shared public VPC hosting Router nic0."
  value       = google_compute_network.public.id
}

output "vpc_data_id" {
  description = "Resource ID of the shared data VPC hosting servers and Router nic1."
  value       = google_compute_network.data.id
}

output "vpc_public_name" {
  description = "Name of the shared public VPC."
  value       = google_compute_network.public.name
}

output "vpc_data_name" {
  description = "Name of the shared data VPC."
  value       = google_compute_network.data.name
}

output "instance_service_account_email" {
  description = "Email address of the shared VM service account."
  value       = google_service_account.instance.email
}

output "team_outputs" {
  description = "Per-team connection details, hostnames, and GCE instance IDs."
  value = [
    for n in local.team_numbers : {
      number                = n
      zone                  = var.zone
      app_hostname          = local.teams[tostring(n)].app_hostname
      router_instance_id    = local.teams[tostring(n)].instances_enabled ? google_compute_instance.router[tostring(n)].instance_id : null
      router_instance_name  = local.teams[tostring(n)].instances_enabled ? google_compute_instance.router[tostring(n)].name : null
      router_public_address = local.teams[tostring(n)].instances_enabled ? google_compute_address.router_public[tostring(n)].address : null
      service_instance_ids = local.teams[tostring(n)].instances_enabled ? [
        for s in local.server_specs : google_compute_instance.server["team${n}-${s.id}"].instance_id
      ] : []
      service_instance_names = local.teams[tostring(n)].instances_enabled ? [
        for s in local.server_specs : google_compute_instance.server["team${n}-${s.id}"].name
      ] : []
      service_public_addresses = local.teams[tostring(n)].instances_enabled ? [
        for s in local.server_specs : google_compute_instance.server["team${n}-${s.id}"].network_interface[0].access_config[0].nat_ip
      ] : []
    }
  ]
}
