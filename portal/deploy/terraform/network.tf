resource "google_compute_network" "portal" {
  name                    = "${var.name}-vpc"
  project                 = var.project_id
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.apis]
}

resource "google_compute_subnetwork" "portal" {
  name                     = "${var.name}-subnet"
  project                  = var.project_id
  region                   = var.region
  network                  = google_compute_network.portal.id
  ip_cidr_range            = local.subnet_cidr
  private_ip_google_access = true
}

# Mandatory regional proxy-only subnet for the Regional External Application Load Balancer.
resource "google_compute_subnetwork" "proxy_only" {
  name          = "${var.name}-proxy-only-subnet"
  project       = var.project_id
  region        = var.region
  network       = google_compute_network.portal.id
  ip_cidr_range = local.proxy_only_subnet_cidr
  purpose       = "REGIONAL_MANAGED_PROXY"
  role          = "ACTIVE"
}

# Private Service Access peering range for Cloud SQL and Memorystore for Redis.
resource "google_compute_global_address" "private_service_access" {
  name          = "${var.name}-psa-range"
  project       = var.project_id
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = local.psa_address
  prefix_length = local.psa_prefix_len
  network       = google_compute_network.portal.id

  depends_on = [google_project_service.apis]
}

resource "google_service_networking_connection" "private_vpc_connection" {
  network                 = google_compute_network.portal.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.private_service_access.name]

  depends_on = [google_project_service.apis]
}

# Static external IP addresses reserved for Cloud NAT so worker SSH to contestant VMs
# originates from predictable allowlistable addresses.
resource "google_compute_address" "nat" {
  count = var.nat_ip_count

  name         = "${var.name}-nat-ip-${count.index + 1}"
  project      = var.project_id
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"

  depends_on = [google_project_service.apis]
}

resource "google_compute_router" "portal" {
  name    = "${var.name}-router"
  project = var.project_id
  region  = var.region
  network = google_compute_network.portal.id
}

resource "google_compute_router_nat" "portal" {
  name                               = "${var.name}-nat"
  project                            = var.project_id
  region                             = var.region
  router                             = google_compute_router.portal.name
  nat_ip_allocate_option             = "MANUAL_ONLY"
  nat_ips                            = [for ip in google_compute_address.nat : ip.self_link]
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.portal.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# Block all unsolicited ingress to private GCE MIG instances; outbound egress goes via Cloud NAT.
resource "google_compute_firewall" "deny_ingress_mig" {
  name      = "${var.name}-deny-ingress-mig"
  project   = var.project_id
  network   = google_compute_network.portal.id
  direction = "INGRESS"
  priority  = 65500

  deny {
    protocol = "all"
  }

  source_ranges = ["0.0.0.0/0"]
  target_tags   = ["${var.name}-mig"]
}

# Allow IAP SSH troubleshooting only when explicitly initiated by authorized IAM admins.
resource "google_compute_firewall" "allow_iap_ssh_mig" {
  name      = "${var.name}-allow-iap-ssh-mig"
  project   = var.project_id
  network   = google_compute_network.portal.id
  direction = "INGRESS"
  priority  = 1000

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }

  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["${var.name}-mig"]
}
