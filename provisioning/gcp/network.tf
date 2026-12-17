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

# ---- Hairpin /32 static routes in data_vpc ----
# GCE /24 subnet routes always beat /24 static routes, so peer server traffic is
# routed via /32 host destinations to Router nic1 (which has can_ip_forward = true).

resource "google_compute_route" "server_peer" {
  for_each = local.server_peer_routes

  name        = "isucon2026-${each.key}"
  network     = google_compute_network.data.id
  dest_range  = each.value.dest_range
  next_hop_ip = each.value.next_hop_ip
  priority    = 100
  tags        = [each.value.src_tag]

  depends_on = [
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
