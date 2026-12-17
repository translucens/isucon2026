locals {
  full_name         = "${var.name}-${var.environment}"
  secret_project_id = coalesce(var.token_secret_project_id, var.project_id)

  labels = {
    project     = "isucon2026"
    environment = var.environment
    component   = "supervisor"
    managed_by  = "terraform"
  }

  required_apis = toset([
    "compute.googleapis.com",
    "artifactregistry.googleapis.com",
    "secretmanager.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "iam.googleapis.com",
  ])

  create_dedicated_network = var.shared_network == null || var.retain_dedicated_network
  create_dedicated_nat     = local.create_dedicated_network && !var.assign_public_ip

  network = (
    var.shared_network != null
    ? var.shared_network.network
    : google_compute_network.supervisor[0].id
  )

  subnetwork = (
    var.shared_network != null
    ? var.shared_network.subnetwork
    : google_compute_subnetwork.supervisor[0].id
  )

  egress_public_ips = (
    var.shared_network != null
    ? var.shared_network.egress_public_ips
    : (local.create_dedicated_nat ? [google_compute_address.egress[0].address] : [])
  )

  service_account_id = trimsuffix(substr("supervisor-${var.environment}", 0, 30), "-")
  repository_url     = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"

  # Either one shared pool ("shared") or one pool per team_id in var.team_ids.
  pools = length(var.team_ids) == 0 ? {
    shared = {
      name     = local.full_name
      team_id  = null
      image    = var.image
      endpoint = var.portal_endpoint
    }
    } : {
    for team_id in var.team_ids :
    "team-${team_id}" => {
      name     = "${local.full_name}-team${team_id}"
      team_id  = team_id
      image    = lookup(var.team_images, team_id, var.image)
      endpoint = lookup(var.team_endpoints, team_id, var.portal_endpoint)
    }
  }
}

resource "google_project_service" "apis" {
  for_each = var.enable_apis ? local.required_apis : toset([])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

resource "google_artifact_registry_repository" "images" {
  project       = var.project_id
  location      = var.region
  repository_id = local.full_name
  description   = "Supervisor and benchmark container images (${var.environment})"
  format        = "DOCKER"
  labels        = local.labels

  docker_config {
    immutable_tags = true
  }

  cleanup_policies {
    id     = "delete-untagged"
    action = "DELETE"

    condition {
      tag_state  = "UNTAGGED"
      older_than = "86400s"
    }
  }

  cleanup_policies {
    id     = "keep-recent-images"
    action = "KEEP"

    most_recent_versions {
      keep_count = var.image_retention_count
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_compute_network" "supervisor" {
  count = local.create_dedicated_network ? 1 : 0

  project                 = var.project_id
  name                    = "${local.full_name}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.apis]
}

resource "google_compute_subnetwork" "supervisor" {
  count = local.create_dedicated_network ? 1 : 0

  project                  = var.project_id
  name                     = "${local.full_name}-subnet"
  region                   = var.region
  network                  = google_compute_network.supervisor[0].id
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true
}

resource "google_compute_address" "egress" {
  count = local.create_dedicated_nat ? 1 : 0

  project      = var.project_id
  name         = "${local.full_name}-egress"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"

  depends_on = [google_project_service.apis]
}

resource "google_compute_router" "supervisor" {
  count = local.create_dedicated_nat ? 1 : 0

  project = var.project_id
  name    = "${local.full_name}-router"
  region  = var.region
  network = google_compute_network.supervisor[0].id
}

resource "google_compute_router_nat" "supervisor" {
  count = local.create_dedicated_nat ? 1 : 0

  project                            = var.project_id
  name                               = "${local.full_name}-nat"
  region                             = var.region
  router                             = google_compute_router.supervisor[0].name
  nat_ip_allocate_option             = "MANUAL_ONLY"
  nat_ips                            = [google_compute_address.egress[0].self_link]
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.supervisor[0].id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

resource "google_compute_firewall" "router_ingress" {
  count = var.router_public_network != null && length(local.egress_public_ips) > 0 ? 1 : 0

  project       = var.project_id
  name          = "${local.full_name}-to-router-8080"
  network       = var.router_public_network
  direction     = "INGRESS"
  description   = "Allow Supervisor static NAT egress to reach contest Router port 8080"
  source_ranges = [for ip in local.egress_public_ips : "${ip}/32"]
  target_tags   = var.router_target_tags

  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }

  depends_on = [google_project_service.apis]
}

resource "google_service_account" "worker" {
  project      = var.project_id
  account_id   = local.service_account_id
  display_name = "ISUCON 2026 Supervisor (${var.environment})"

  depends_on = [google_project_service.apis]
}

resource "google_secret_manager_secret_iam_member" "token_accessor" {
  project   = local.secret_project_id
  secret_id = var.token_secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.worker.email}"

  depends_on = [google_project_service.apis]
}

resource "google_artifact_registry_repository_iam_member" "image_reader" {
  project    = var.project_id
  location   = var.region
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.worker.email}"
}

resource "google_project_iam_member" "logging_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.worker.email}"
}

resource "google_project_iam_member" "monitoring_writer" {
  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.worker.email}"
}

module "supervisor_pool" {
  source   = "./modules/supervisor-pool"
  for_each = local.pools

  project_id                  = var.project_id
  region                      = var.region
  zones                       = var.zones
  name                        = each.value.name
  environment                 = var.environment
  image                       = each.value.image
  portal_endpoint             = each.value.endpoint
  token_secret_id             = var.token_secret_id
  token_secret_project_id     = local.secret_project_id
  token_secret_version        = var.token_secret_version
  token_secret_json_key       = var.token_secret_json_key
  instance_name               = var.instance_name
  team_id                     = each.value.team_id
  desired_count               = var.desired_count
  machine_type                = var.machine_type
  cos_image                   = var.cos_image
  boot_disk_type              = var.boot_disk_type
  boot_disk_size_gb           = var.boot_disk_size_gb
  network                     = local.network
  subnetwork                  = local.subnetwork
  assign_public_ip            = var.assign_public_ip
  benchmark_scale             = var.benchmark_scale
  benchmark_timeout           = var.benchmark_timeout
  hard_timeout                = var.hard_timeout
  benchmark_images            = var.benchmark_images
  benchmark_image_digests     = var.benchmark_image_digests
  require_router_registration = var.require_router_registration
  target_overrides            = var.target_overrides
  max_surge_fixed             = var.max_surge_fixed
  max_unavailable_fixed       = var.max_unavailable_fixed
  create_service_account      = false
  service_account_email       = google_service_account.worker.email
  labels                      = local.labels

  depends_on = [
    google_compute_router_nat.supervisor,
    google_compute_firewall.router_ingress,
    google_secret_manager_secret_iam_member.token_accessor,
    google_artifact_registry_repository_iam_member.image_reader,
    google_project_iam_member.logging_writer,
    google_project_iam_member.monitoring_writer,
  ]
}
