# GCE forbids attaching two NICs of one VM to the same VPC, so the Router's
# public interface (nic0) and internal data interface (nic1) live in separate VPCs.

resource "google_compute_network" "public" {
  name                    = "isucon2026-public"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
  mtu                     = local.public_vpc_mtu

  depends_on = [google_project_service.required]
}

resource "google_compute_network" "data" {
  name                    = "isucon2026-data"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
  mtu                     = local.data_vpc_mtu

  depends_on = [google_project_service.required]
}

# ---- Per-team subnets ----

resource "google_compute_subnetwork" "router_public" {
  for_each = local.teams

  name          = "isucon2026-${each.value.prefix}-router-public"
  network       = google_compute_network.public.id
  region        = var.region
  ip_cidr_range = each.value.router_public_subnet_cidr
}

resource "google_compute_subnetwork" "router_data" {
  for_each = local.teams

  name          = "isucon2026-${each.value.prefix}-router-data"
  network       = google_compute_network.data.id
  region        = var.region
  ip_cidr_range = each.value.router_data_subnet_cidr
}

resource "google_compute_subnetwork" "server" {
  for_each = local.team_servers

  name          = "isucon2026-${each.key}"
  network       = google_compute_network.data.id
  region        = var.region
  ip_cidr_range = each.value.subnet_cidr
}

# Regional static external IPv4 for each active team's Router nic0 so data_vpc
# egress DENY rules know the exact Router public IP without circular dependencies.
resource "google_compute_address" "router_public" {
  for_each = local.enabled_teams

  name         = "isucon2026-${each.value.prefix}-router-public-ip"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"

  depends_on = [google_project_service.required]
}

# ---- Hairpin Policy-Based Routes via per-team Internal Passthrough NLB ----
# GCP VPC rejects static routes whose dest_range falls within a local subnet
# CIDR and always prefers local subnet routes over static routes. Policy-Based
# Routes evaluate before subnet routes and redirect server-to-server traffic
# (192.168.(16*(n-1)).0/21) to a global-access Internal Passthrough NLB backed
# by the team's Router VM (targeting nic1 in data_vpc). Router itself lacks the
# teamN-server tag, so its forwarded packets follow normal data_vpc subnet
# routes directly to the destination server.

resource "google_compute_region_health_check" "router_data_ilb" {
  name                = "isucon2026-router-data-hc"
  region              = var.region
  check_interval_sec  = 5
  timeout_sec         = 5
  healthy_threshold   = 2
  unhealthy_threshold = 2

  http_health_check {
    port         = local.router_status_port
    request_path = "/healthz"
  }

  depends_on = [google_project_service.required]
}

# Unmanaged instance group network must match backend VMs' nic0 VPC (public_vpc);
# the regional backend service below sets network = data_vpc so GCP delivers
# load-balanced traffic and health checks to Router nic1 (data0).
resource "google_compute_instance_group" "router" {
  for_each = local.enabled_teams

  name      = "isucon2026-${each.value.prefix}-router"
  zone      = var.zone
  network   = google_compute_network.public.id
  instances = [google_compute_instance.router[each.key].self_link]
}

resource "google_compute_region_backend_service" "router_data_ilb" {
  for_each = local.enabled_teams

  name                  = "isucon2026-${each.value.prefix}-router-data-ilb"
  region                = var.region
  load_balancing_scheme = "INTERNAL"
  protocol              = "TCP"
  network               = google_compute_network.data.id
  health_checks         = [google_compute_region_health_check.router_data_ilb.id]

  backend {
    group = google_compute_instance_group.router[each.key].id
  }
}

# Next-hop ILBs must NOT use L3_DEFAULT; GCP automatically forwards all VPC
# protocols (TCP, UDP, ICMP) on all ports when an ILB is a route next hop.
# allow_global_access = true is required by Policy-Based Routes.
resource "google_compute_forwarding_rule" "router_data_ilb" {
  for_each = local.enabled_teams

  name                  = "isucon2026-${each.value.prefix}-router-data-ilb"
  region                = var.region
  load_balancing_scheme = "INTERNAL"
  ip_protocol           = "TCP"
  all_ports             = true
  allow_global_access   = true
  backend_service       = google_compute_region_backend_service.router_data_ilb[each.key].id
  network               = google_compute_network.data.id
  subnetwork            = google_compute_subnetwork.router_data[each.key].id
  ip_address            = each.value.router_data_ilb_ip
}

resource "google_network_connectivity_policy_based_route" "server_hairpin" {
  for_each = local.enabled_teams

  name            = "isucon2026-${each.value.prefix}-server-hairpin"
  network         = google_compute_network.data.id
  priority        = 100 + each.value.number
  next_hop_ilb_ip = google_compute_forwarding_rule.router_data_ilb[each.key].ip_address

  filter {
    protocol_version = "IPV4"
    ip_protocol      = "ALL"
    src_range        = each.value.server_supernet_cidr
    dest_range       = each.value.server_supernet_cidr
  }

  virtual_machine {
    tags = ["${each.value.prefix}-server"]
  }

  depends_on = [
    google_project_service.required,
    google_compute_subnetwork.router_data,
    google_compute_subnetwork.server,
  ]
}

# ---- Firewalls in public_vpc ----

resource "google_compute_firewall" "router_public_client" {
  count = length(var.client_cidrs) > 0 ? 1 : 0

  name          = "isucon2026-router-public-client"
  network       = google_compute_network.public.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = var.client_cidrs
  target_tags   = ["isucon2026-router-public"]

  allow {
    protocol = "tcp"
    ports    = ["443", "8080"]
  }
}

resource "google_compute_firewall" "router_public_iap_ssh" {
  name          = "isucon2026-router-public-iap-ssh"
  network       = google_compute_network.public.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.iap_cidr]
  target_tags   = ["isucon2026-router-public"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# ---- Firewalls in data_vpc ----

resource "google_compute_firewall" "router_data_health_check" {
  name          = "isucon2026-router-data-health-check"
  network       = google_compute_network.data.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = local.health_check_cidrs
  target_tags   = ["isucon2026-router-data"]

  allow {
    protocol = "tcp"
    ports    = [tostring(local.router_status_port)]
  }
}

resource "google_compute_firewall" "router_data_ingress" {
  for_each = local.teams

  name      = "isucon2026-${each.value.prefix}-router-data-ingress"
  network   = google_compute_network.data.id
  direction = "INGRESS"
  priority  = 1000
  source_ranges = [
    for s in local.server_specs : each.value.servers[s.id].subnet_cidr
  ]
  target_tags = ["${each.value.prefix}-router-data"]

  allow {
    protocol = "all"
  }
}

resource "google_compute_firewall" "server_internal_ingress" {
  for_each = local.team_servers

  name          = "isucon2026-${each.key}-internal-ingress"
  network       = google_compute_network.data.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = each.value.ingress_cidrs
  target_tags   = [each.value.tag]

  allow {
    protocol = "all"
  }
}

resource "google_compute_firewall" "server_iap_ssh" {
  name          = "isucon2026-server-iap-ssh"
  network       = google_compute_network.data.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = [local.iap_cidr]
  target_tags   = ["isucon2026-server"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "server_direct_ssh" {
  count = length(var.ssh_cidrs) > 0 ? 1 : 0

  name          = "isucon2026-server-direct-ssh"
  network       = google_compute_network.data.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = var.ssh_cidrs
  target_tags   = ["isucon2026-server"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# Block servers from bypassing inter-region tc shaping by reaching the Router's
# external IPv4 or public subnet directly.
resource "google_compute_firewall" "server_deny_router_public_egress" {
  for_each = local.teams

  name      = "isucon2026-${each.value.prefix}-deny-router-public-egress"
  network   = google_compute_network.data.id
  direction = "EGRESS"
  priority  = 100
  destination_ranges = concat(
    each.value.instances_enabled ? ["${google_compute_address.router_public[each.key].address}/32"] : [],
    [each.value.router_public_subnet_cidr],
  )
  target_tags = ["${each.value.prefix}-server"]

  deny {
    protocol = "all"
  }
}
