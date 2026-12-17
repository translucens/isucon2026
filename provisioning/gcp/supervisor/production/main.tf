locals {
  labels = {
    project     = "isucon2026"
    environment = "production"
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

  create_vpc = var.portal_network == null
  network    = local.create_vpc ? google_compute_network.production[0].id : var.portal_network

  # Only create Cloud NAT if workers are private (assign_public_ip = false).
  create_nat = !var.assign_public_ip

  repository_url = (
    var.create_artifact_registry
    ? "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images[0].repository_id}"
    : null
  )

  artifact_registry_ref = (
    var.artifact_registry_repository != null
    ? var.artifact_registry_repository
    : (
      var.create_artifact_registry
      ? {
        project    = var.project_id
        location   = var.region
        repository = google_artifact_registry_repository.images[0].name
      }
      : null
    )
  )
}

resource "google_project_service" "apis" {
  for_each = var.enable_apis ? local.required_apis : toset([])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

resource "google_artifact_registry_repository" "images" {
  count = var.create_artifact_registry ? 1 : 0

  project       = var.project_id
  location      = var.region
  repository_id = var.name
  description   = "Production Supervisor and benchmark container images"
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

resource "google_compute_network" "production" {
  count = local.create_vpc ? 1 : 0

  project                 = var.project_id
  name                    = "${var.name}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.apis]
}

resource "google_compute_subnetwork" "pool" {
  project                  = var.project_id
  name                     = "${var.name}-subnet"
  region                   = var.region
  network                  = local.network
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true

  depends_on = [google_project_service.apis]
}

resource "google_compute_address" "egress" {
  count = local.create_nat ? 1 : 0

  project      = var.project_id
  name         = "${var.name}-egress"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"

  depends_on = [google_project_service.apis]
}

resource "google_compute_router" "production" {
  count = local.create_nat ? 1 : 0

  project = var.project_id
  name    = "${var.name}-router"
  region  = var.region
  network = local.network
}

resource "google_compute_router_nat" "production" {
  count = local.create_nat ? 1 : 0

  project                            = var.project_id
  name                               = "${var.name}-nat"
  region                             = var.region
  router                             = google_compute_router.production[0].name
  nat_ip_allocate_option             = "MANUAL_ONLY"
  nat_ips                            = [google_compute_address.egress[0].self_link]
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.pool.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

module "supervisor_pool" {
  source = "../modules/supervisor-pool"

  project_id                   = var.project_id
  region                       = var.region
  zones                        = var.zones
  name                         = var.name
  environment                  = "production"
  image                        = var.image
  portal_endpoint              = var.portal_endpoint
  token_secret_id              = var.token_secret_id
  token_secret_project_id      = var.token_secret_project_id
  token_secret_version         = var.token_secret_version
  token_secret_json_key        = var.token_secret_json_key
  instance_name                = ""
  team_id                      = null
  desired_count                = var.desired_count
  machine_type                 = var.machine_type
  cos_image                    = var.cos_image
  boot_disk_type               = var.boot_disk_type
  boot_disk_size_gb            = var.boot_disk_size_gb
  network                      = local.network
  subnetwork                   = google_compute_subnetwork.pool.id
  assign_public_ip             = var.assign_public_ip
  benchmark_scale              = "large"
  benchmark_timeout            = var.benchmark_timeout
  hard_timeout                 = var.hard_timeout
  benchmark_images             = var.benchmark_images
  benchmark_image_digests      = var.benchmark_image_digests
  require_router_registration  = true
  max_surge_fixed              = 0
  artifact_registry_repository = local.artifact_registry_ref
  labels                       = local.labels

  depends_on = [
    google_project_service.apis,
    google_compute_router_nat.production,
  ]
}
