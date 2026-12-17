mock_provider "google" {
  mock_resource "google_compute_address" {
    defaults = {
      address = "34.84.20.30"
    }
  }

  mock_resource "google_compute_instance" {
    defaults = {
      instance_id = "2234567890123456789"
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

run "disables_selected_teams_instances_while_preserving_networks" {
  command = apply

  variables {
    project_id              = "isucon2026-test"
    team_count              = 6
    disabled_instance_teams = [1, 2, 3]
    service_image           = "projects/isucon2026-test/global/images/isucon2026-problem-server-fixed"
    router_image            = "projects/isucon2026-test/global/images/isucon2026-router-fixed"
  }

  # Only teams 4, 5, 6 create VMs (3 Routers + 12 Servers = 15 VMs)
  assert {
    condition     = length(google_compute_instance.router) == 3 && length(google_compute_instance.server) == 12
    error_message = "Expected 3 Routers and 12 servers for enabled teams 4..6."
  }

  assert {
    condition     = alltrue([for k, _ in google_compute_instance.router : contains(["4", "5", "6"], k)])
    error_message = "Only teams 4, 5, 6 should have Router instances."
  }

  assert {
    condition     = length(google_compute_address.router_public) == 3
    error_message = "Only enabled teams should allocate Router static external IPs."
  }

  # All 6 teams preserve their subnets and firewalls; enabled teams create ILB + PBR
  assert {
    condition     = length(google_compute_subnetwork.router_public) == 6 && length(google_compute_subnetwork.router_data) == 6 && length(google_compute_subnetwork.server) == 24
    error_message = "All 6 teams must preserve all 36 subnets."
  }

  assert {
    condition     = length(google_compute_forwarding_rule.router_data_ilb) == 3 && length(google_network_connectivity_policy_based_route.server_hairpin) == 3
    error_message = "Only enabled teams 4..6 should create next-hop ILBs and Policy-Based Routes."
  }

  assert {
    condition     = google_network_connectivity_policy_based_route.server_hairpin["4"].priority == 104 && google_network_connectivity_policy_based_route.server_hairpin["5"].priority == 105 && google_network_connectivity_policy_based_route.server_hairpin["6"].priority == 106
    error_message = "Each team's Policy-Based Route in data_vpc must have a unique priority."
  }

  # Disabled team 1 egress DENY blocks public subnet CIDR without requiring an allocated external IP
  assert {
    condition     = length(google_compute_firewall.server_deny_router_public_egress["1"].destination_ranges) == 1 && contains(google_compute_firewall.server_deny_router_public_egress["1"].destination_ranges, "192.168.11.0/24")
    error_message = "Disabled team 1 egress DENY should block only its router public subnet CIDR."
  }

  # Enabled team 4 egress DENY blocks both external IP/32 and public subnet CIDR
  assert {
    condition     = length(google_compute_firewall.server_deny_router_public_egress["4"].destination_ranges) == 2 && contains(google_compute_firewall.server_deny_router_public_egress["4"].destination_ranges, "34.84.20.30/32")
    error_message = "Enabled team 4 egress DENY must block both Router external IP and public subnet."
  }

  # Outputs reflect disabled vs enabled teams cleanly
  assert {
    condition     = output.team_outputs[0].router_instance_id == null && length(output.team_outputs[0].service_instance_ids) == 0
    error_message = "Disabled team 1 must report null router_instance_id and empty service_instance_ids."
  }

  assert {
    condition     = output.team_outputs[3].router_instance_id != null && length(output.team_outputs[3].service_instance_ids) == 4
    error_message = "Enabled team 4 must report Router and 4 server instance IDs."
  }
}
