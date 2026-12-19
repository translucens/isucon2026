mock_provider "google" {
  mock_data "google_compute_image" {
    defaults = {
      self_link = "https://www.googleapis.com/compute/v1/projects/isucon2026-test/global/images/isucon2026-mock-image"
    }
  }

  mock_resource "google_compute_address" {
    defaults = {
      address = "34.84.10.20"
    }
  }

  mock_resource "google_compute_instance" {
    defaults = {
      instance_id = "1234567890123456789"
    }
  }

  mock_resource "google_service_account" {
    defaults = {
      email = "isucon2026-instance@isucon2026-test.iam.gserviceaccount.com"
    }
  }
}

mock_provider "tls" {
  mock_resource "tls_private_key" {
    defaults = {
      private_key_pem = "-----BEGIN EC PRIVATE KEY-----\nMOCKKEY\n-----END EC PRIVATE KEY-----"
    }
  }

  mock_resource "tls_self_signed_cert" {
    defaults = {
      cert_pem = "-----BEGIN CERTIFICATE-----\nMOCKCERT\n-----END CERTIFICATE-----"
    }
  }
}

run "default_single_team_topology" {
  command = apply

  variables {
    project_id   = "isucon2026-test"
    client_cidrs = ["203.0.113.10/32"]
  }

  # Required Google APIs enabled with disable_on_destroy = false
  assert {
    condition     = length(google_project_service.required) == 5 && contains(keys(google_project_service.required), "networkconnectivity.googleapis.com")
    error_message = "Expected 5 required Google APIs including networkconnectivity.googleapis.com."
  }

  assert {
    condition     = alltrue([for _, svc in google_project_service.required : svc.disable_on_destroy == false])
    error_message = "All required APIs must keep disable_on_destroy = false."
  }

  # roles/compute.viewer is omitted by default in multi-team shared projects
  assert {
    condition     = length(google_project_iam_member.instance_compute_viewer) == 0
    error_message = "roles/compute.viewer must be disabled by default to prevent cross-team metadata leaks."
  }

  # 2-VPC topology with exact MTU configuration
  assert {
    condition     = google_compute_network.public.mtu == 1460 && !google_compute_network.public.auto_create_subnetworks
    error_message = "public VPC must be custom-mode with MTU 1460."
  }

  assert {
    condition     = google_compute_network.data.mtu == 8896 && !google_compute_network.data.auto_create_subnetworks
    error_message = "data VPC must be custom-mode with jumbo MTU 8896."
  }

  # Team 1 subnet CIDRs
  assert {
    condition     = google_compute_subnetwork.server["team1-app1"].ip_cidr_range == "192.168.1.0/24"
    error_message = "team1-app1 subnet must be 192.168.1.0/24."
  }

  assert {
    condition     = google_compute_subnetwork.server["team1-app2"].ip_cidr_range == "192.168.2.0/24"
    error_message = "team1-app2 subnet must be 192.168.2.0/24."
  }

  assert {
    condition     = google_compute_subnetwork.server["team1-app3"].ip_cidr_range == "192.168.3.0/24"
    error_message = "team1-app3 subnet must be 192.168.3.0/24."
  }

  assert {
    condition     = google_compute_subnetwork.server["team1-db1"].ip_cidr_range == "192.168.4.0/24"
    error_message = "team1-db1 subnet must be 192.168.4.0/24."
  }

  assert {
    condition     = google_compute_subnetwork.router_data["1"].ip_cidr_range == "192.168.10.0/24"
    error_message = "team1 router data subnet must be 192.168.10.0/24."
  }

  assert {
    condition     = google_compute_subnetwork.router_public["1"].ip_cidr_range == "192.168.11.0/24"
    error_message = "team1 router public subnet must be 192.168.11.0/24."
  }

  # Internal Passthrough NLB + Policy-Based Route hairpin routing through Router nic1
  assert {
    condition     = google_compute_region_health_check.router_data_ilb.http_health_check[0].port == 18081 && google_compute_region_health_check.router_data_ilb.http_health_check[0].request_path == "/healthz"
    error_message = "Router data ILB health check must probe HTTP /healthz on port 18081."
  }

  assert {
    condition     = google_compute_instance_group.router["1"].network == google_compute_network.public.id
    error_message = "Unmanaged instance group network must match Router nic0 VPC (public)."
  }

  assert {
    condition     = google_compute_region_backend_service.router_data_ilb["1"].load_balancing_scheme == "INTERNAL" && google_compute_region_backend_service.router_data_ilb["1"].protocol == "TCP" && google_compute_region_backend_service.router_data_ilb["1"].network == google_compute_network.data.id
    error_message = "Regional backend service must be INTERNAL TCP on data_vpc to target Router nic1."
  }

  assert {
    condition     = google_compute_forwarding_rule.router_data_ilb["1"].load_balancing_scheme == "INTERNAL" && google_compute_forwarding_rule.router_data_ilb["1"].ip_protocol == "TCP" && google_compute_forwarding_rule.router_data_ilb["1"].all_ports == true && google_compute_forwarding_rule.router_data_ilb["1"].allow_global_access == true && google_compute_forwarding_rule.router_data_ilb["1"].ip_address == "192.168.10.20"
    error_message = "Next-hop ILB forwarding rule must use INTERNAL TCP, all_ports=true, allow_global_access=true, and VIP 192.168.10.20."
  }

  assert {
    condition     = length(google_network_connectivity_policy_based_route.server_hairpin) == 1 && google_network_connectivity_policy_based_route.server_hairpin["1"].next_hop_ilb_ip == "192.168.10.20" && google_network_connectivity_policy_based_route.server_hairpin["1"].priority == 101
    error_message = "Team 1 Policy-Based Route must point to ILB VIP 192.168.10.20 with priority 101."
  }

  assert {
    condition     = google_network_connectivity_policy_based_route.server_hairpin["1"].filter[0].protocol_version == "IPV4" && google_network_connectivity_policy_based_route.server_hairpin["1"].filter[0].ip_protocol == "ALL" && google_network_connectivity_policy_based_route.server_hairpin["1"].filter[0].src_range == "192.168.0.0/21" && google_network_connectivity_policy_based_route.server_hairpin["1"].filter[0].dest_range == "192.168.0.0/21"
    error_message = "Team 1 PBR filter must match IPV4 ALL traffic within 192.168.0.0/21."
  }

  assert {
    condition     = contains(google_network_connectivity_policy_based_route.server_hairpin["1"].virtual_machine[0].tags, "team1-server")
    error_message = "Team 1 PBR must scope to team1-server tag only (excluding Router)."
  }

  assert {
    condition     = contains(google_compute_firewall.router_data_health_check.source_ranges, "35.191.0.0/16") && contains(google_compute_firewall.router_data_health_check.source_ranges, "130.211.0.0/22") && contains(google_compute_firewall.router_data_health_check.target_tags, "isucon2026-router-data")
    error_message = "data_vpc firewall must allow GCP health check probes to Router data tag."
  }

  # Router VM specs & dual-NIC layout
  assert {
    condition     = google_compute_instance.router["1"].machine_type == "c4-highcpu-4"
    error_message = "Default Router machine type must be c4-highcpu-4."
  }

  assert {
    condition     = google_compute_instance.router["1"].can_ip_forward == true
    error_message = "Router must enable IP forwarding."
  }

  assert {
    condition     = google_compute_instance.router["1"].boot_disk[0].initialize_params[0].size == 20 && google_compute_instance.router["1"].boot_disk[0].initialize_params[0].type == "hyperdisk-balanced"
    error_message = "Router boot disk must be 20 GB hyperdisk-balanced."
  }

  assert {
    condition     = length(google_compute_instance.router["1"].network_interface) == 2
    error_message = "Router must attach exactly 2 NICs."
  }

  assert {
    condition     = google_compute_instance.router["1"].network_interface[0].network_ip == "192.168.11.10" && google_compute_instance.router["1"].network_interface[1].network_ip == "192.168.10.10"
    error_message = "Router nic0 must be 192.168.11.10 and nic1 must be 192.168.10.10."
  }

  # Server VM specs & pd-ssd DB/Asia sizing
  assert {
    condition     = google_compute_instance.server["team1-db1"].machine_type == "n1-custom-2-4096" && google_compute_instance.server["team1-db1"].min_cpu_platform == "Intel Skylake"
    error_message = "Default db1 machine type must be n1-custom-2-4096 on Intel Skylake."
  }

  assert {
    condition     = google_compute_instance.server["team1-db1"].boot_disk[0].initialize_params[0].size == 200 && google_compute_instance.server["team1-db1"].boot_disk[0].initialize_params[0].type == "pd-ssd"
    error_message = "db1 boot disk must be 200 GB pd-ssd."
  }

  assert {
    condition     = google_compute_instance.server["team1-app1"].machine_type == "n1-custom-2-4096" && google_compute_instance.server["team1-app1"].min_cpu_platform == "Intel Skylake" && google_compute_instance.server["team1-app1"].boot_disk[0].initialize_params[0].size == 60 && google_compute_instance.server["team1-app1"].boot_disk[0].initialize_params[0].type == "pd-ssd"
    error_message = "app1 must be n1-custom-2-4096 on Intel Skylake with 60 GB pd-ssd."
  }

  assert {
    condition     = google_compute_instance.server["team1-app2"].machine_type == "c4-highcpu-2" && google_compute_instance.server["team1-app2"].boot_disk[0].initialize_params[0].size == 60 && google_compute_instance.server["team1-app2"].boot_disk[0].initialize_params[0].type == "hyperdisk-balanced"
    error_message = "app2 must be c4-highcpu-2 with 60 GB hyperdisk-balanced."
  }

  # Firewalls: client ingress, IAP SSH, anti-bypass egress DENY
  assert {
    condition     = length(google_compute_firewall.router_public_client) == 1 && contains(google_compute_firewall.router_public_client[0].source_ranges, "203.0.113.10/32")
    error_message = "router_public_client firewall must allow configured client_cidrs."
  }

  assert {
    condition     = contains(google_compute_firewall.router_public_iap_ssh.source_ranges, "35.235.240.0/20") && contains(google_compute_firewall.server_iap_ssh.source_ranges, "35.235.240.0/20")
    error_message = "Cloud IAP SSH range 35.235.240.0/20 must be permitted on both VPCs."
  }

  assert {
    condition     = length(google_compute_firewall.server_direct_ssh) == 0
    error_message = "Direct SSH firewall must not be created when ssh_cidrs is empty."
  }

  assert {
    condition     = google_compute_firewall.server_deny_router_public_egress["1"].direction == "EGRESS" && google_compute_firewall.server_deny_router_public_egress["1"].priority == 100
    error_message = "Egress anti-bypass rule must be priority 100 EGRESS DENY."
  }

  assert {
    condition     = contains(google_compute_firewall.server_deny_router_public_egress["1"].destination_ranges, "34.84.10.20/32") && contains(google_compute_firewall.server_deny_router_public_egress["1"].destination_ranges, "192.168.11.0/24")
    error_message = "Egress DENY rule must block both Router external IP/32 and Router public subnet CIDR."
  }

  assert {
    condition     = contains(google_compute_firewall.server_internal_ingress["team1-app1"].source_ranges, "192.168.10.10/32") && contains(google_compute_firewall.server_internal_ingress["team1-app1"].source_ranges, "192.168.4.0/24") && !contains(google_compute_firewall.server_internal_ingress["team1-app1"].source_ranges, "192.168.1.0/24")
    error_message = "Server internal ingress must allow Router data IP and peer subnets only."
  }

  # Outputs
  assert {
    condition     = length(output.team_outputs) == 1 && output.team_outputs[0].app_hostname == "app.team1-gcp.127.0.0.1.nip.io"
    error_message = "team_outputs must expose app.team1-gcp.127.0.0.1.nip.io."
  }

  assert {
    condition     = output.team_outputs[0].zone == "us-west1-a" && output.team_outputs[0].router_public_address == "34.84.10.20" && length(output.team_outputs[0].service_instance_ids) == 4
    error_message = "team_outputs must include zone, Router public IP, and 4 service instance IDs."
  }
}
