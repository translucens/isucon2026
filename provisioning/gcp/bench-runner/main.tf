locals {
  full_name = "${var.name}-${var.environment}"

  labels = {
    project     = "isucon2026"
    environment = var.environment
    component   = "bench-runner"
    managed_by  = "terraform"
  }

  required_apis = toset([
    "run.googleapis.com",
    "artifactregistry.googleapis.com",
    "storage.googleapis.com",
    "compute.googleapis.com",
    "iap.googleapis.com",
    "logging.googleapis.com",
  ])

  use_dedicated_network = var.shared_network == null

  network = (
    local.use_dedicated_network
    ? google_compute_network.bench[0].id
    : var.shared_network.network
  )

  subnetwork = (
    local.use_dedicated_network
    ? google_compute_subnetwork.bench[0].id
    : var.shared_network.subnetwork
  )

  egress_public_ips = (
    local.use_dedicated_network
    ? [google_compute_address.egress[0].address]
    : var.shared_network.egress_public_ips
  )

  service_account_id = substr("bench-runner-${var.environment}", 0, 30)

  repository_url = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"

  # Single-container entrypoint for Cloud Run v2 Job:
  # - Writes benchmark outputs and sampler.sh stats to local /results (emptyDir)
  #   so GCS FUSE I/O never affects benchmark timing.
  # - Mounts the results bucket at /gcs so assets/merged.zip and
  #   assets/image-digests-large.bin are directly readable without signed URLs.
  # - Copies /results to /gcs/runs/$RUN_ID/ when the benchmark finishes.
  bench_entrypoint = <<-EOT
    set -u
    : "$${RUN_ID:?RUN_ID must be set}"
    : "$${BENCH_TARGET:?BENCH_TARGET must be set}"
    : "$${BENCH_HOST:?BENCH_HOST must be set}"
    scale="$${BENCH_SCALE:-large}"
    set -- -target "$BENCH_TARGET" -target-port 8080 -host "$BENCH_HOST" -scale "$scale"
    if [ -n "$${BENCH_PHOTOS:-}" ] && [ "$${BENCH_PHOTOS}" != "none" ]; then
      case "$BENCH_PHOTOS" in
        /*|https://*) set -- "$@" -images "$BENCH_PHOTOS" ;;
        *) set -- "$@" -images "/gcs/$BENCH_PHOTOS" ;;
      esac
    fi
    if [ -n "$${BENCH_DIGESTS:-}" ] && [ "$${BENCH_DIGESTS}" != "none" ]; then
      case "$BENCH_DIGESTS" in
        /*|https://*) export ISUXBENCH_IMAGE_DIGESTS="$BENCH_DIGESTS" ;;
        *) export ISUXBENCH_IMAGE_DIGESTS="/gcs/$BENCH_DIGESTS" ;;
      esac
    fi
    if [ -n "$${BENCH_EXTRA_ARGS:-}" ]; then
      # shellcheck disable=SC2086
      set -- "$@" $BENCH_EXTRA_ARGS
    fi
    sh -c "$SAMPLER_SCRIPT" sampler /results/.stop 3600 >/results/stats.tsv 2>/dev/null &
    sampler=$!
    { /usr/local/bin/isureal-bench "$@" 2>&1 >/results/result.json; echo "$?" >/results/exit-code; } | tee /results/bench.log >&2
    touch /results/.stop
    wait "$sampler" || true
    rm -f /results/.stop
    mkdir -p "/gcs/runs/$${RUN_ID}"
    cp -a /results/. "/gcs/runs/$${RUN_ID}/"
    exit "$(cat /results/exit-code)"
  EOT
}

resource "google_project_service" "apis" {
  for_each = var.enable_apis ? local.required_apis : toset([])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

resource "random_id" "bucket_suffix" {
  byte_length = 4
}

resource "google_artifact_registry_repository" "images" {
  project       = var.project_id
  location      = var.region
  repository_id = local.full_name
  description   = "Benchmark runner container images (${var.environment})"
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

resource "google_storage_bucket" "results" {
  project                     = var.project_id
  name                        = "${local.full_name}-results-${random_id.bucket_suffix.hex}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = var.bucket_force_destroy
  labels                      = local.labels

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age            = var.result_retention_days
      matches_prefix = ["runs/", "host-stats/"]
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_compute_network" "bench" {
  count = local.use_dedicated_network ? 1 : 0

  project                 = var.project_id
  name                    = "${local.full_name}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.apis]
}

resource "google_compute_subnetwork" "bench" {
  count = local.use_dedicated_network ? 1 : 0

  project                  = var.project_id
  name                     = "${local.full_name}-subnet"
  region                   = var.region
  network                  = google_compute_network.bench[0].id
  ip_cidr_range            = var.subnet_cidr
  private_ip_google_access = true
}

resource "google_compute_address" "egress" {
  count = local.use_dedicated_network ? 1 : 0

  project      = var.project_id
  name         = "${local.full_name}-egress"
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"

  depends_on = [google_project_service.apis]
}

resource "google_compute_router" "bench" {
  count = local.use_dedicated_network ? 1 : 0

  project = var.project_id
  name    = "${local.full_name}-router"
  region  = var.region
  network = google_compute_network.bench[0].id
}

resource "google_compute_router_nat" "bench" {
  count = local.use_dedicated_network ? 1 : 0

  project                            = var.project_id
  name                               = "${local.full_name}-nat"
  region                             = var.region
  router                             = google_compute_router.bench[0].name
  nat_ip_allocate_option             = "MANUAL_ONLY"
  nat_ips                            = [google_compute_address.egress[0].self_link]
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.bench[0].id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

resource "google_compute_firewall" "router_ingress" {
  count = var.router_public_network != null ? 1 : 0

  project       = var.project_id
  name          = "${local.full_name}-to-router-8080"
  network       = var.router_public_network
  direction     = "INGRESS"
  description   = "Allow bench-runner static NAT egress to reach contest Router port 8080"
  source_ranges = [for ip in local.egress_public_ips : "${ip}/32"]
  target_tags   = var.router_target_tags

  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }

  depends_on = [google_project_service.apis]
}

resource "google_service_account" "runner" {
  project      = var.project_id
  account_id   = local.service_account_id
  display_name = "ISUCON 2026 Bench Runner (${var.environment})"

  depends_on = [google_project_service.apis]
}

resource "google_storage_bucket_iam_member" "results_object_creator" {
  bucket = google_storage_bucket.results.name
  role   = "roles/storage.objectCreator"
  member = "serviceAccount:${google_service_account.runner.email}"
}

resource "google_storage_bucket_iam_member" "results_object_viewer" {
  bucket = google_storage_bucket.results.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.runner.email}"
}

resource "google_artifact_registry_repository_iam_member" "images_reader" {
  project    = var.project_id
  location   = var.region
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.runner.email}"
}

resource "google_project_iam_member" "logging_writer" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.runner.email}"
}

resource "google_cloud_run_v2_job" "bench" {
  project             = var.project_id
  name                = local.full_name
  location            = var.region
  deletion_protection = false
  labels              = local.labels

  template {
    parallelism = 1
    task_count  = 1

    template {
      execution_environment = "EXECUTION_ENVIRONMENT_GEN2"
      max_retries           = 0
      timeout               = var.timeout
      service_account       = google_service_account.runner.email

      vpc_access {
        egress = "ALL_TRAFFIC"

        network_interfaces {
          network    = local.network
          subnetwork = local.subnetwork
        }
      }

      volumes {
        name = "results"
        empty_dir {
          medium = "MEMORY"
        }
      }

      volumes {
        name = "gcs"
        gcs {
          bucket    = google_storage_bucket.results.name
          read_only = false
        }
      }

      containers {
        name    = "bench"
        image   = var.image
        command = ["/bin/sh", "-c"]
        args    = [local.bench_entrypoint]

        resources {
          limits = {
            cpu    = var.cpu
            memory = var.memory
          }
        }

        volume_mounts {
          name       = "results"
          mount_path = "/results"
        }

        volume_mounts {
          name       = "gcs"
          mount_path = "/gcs"
        }

        env {
          name  = "RESULTS_BUCKET"
          value = google_storage_bucket.results.name
        }

        env {
          name  = "RUN_ID"
          value = var.default_run_id
        }

        env {
          name  = "BENCH_TARGET"
          value = var.default_target
        }

        env {
          name  = "BENCH_HOST"
          value = var.default_host
        }

        env {
          name  = "BENCH_SCALE"
          value = var.default_scale
        }

        env {
          name  = "BENCH_PHOTOS"
          value = "assets/merged.zip"
        }

        env {
          name  = "BENCH_DIGESTS"
          value = "assets/image-digests-large.bin"
        }

        env {
          name  = "BENCH_EXTRA_ARGS"
          value = ""
        }

        env {
          name  = "SAMPLER_SCRIPT"
          value = file("${path.module}/sampler.sh")
        }
      }
    }
  }

  depends_on = [
    google_project_service.apis,
    google_compute_router_nat.bench,
    google_storage_bucket_iam_member.results_object_creator,
    google_storage_bucket_iam_member.results_object_viewer,
    google_artifact_registry_repository_iam_member.images_reader,
    google_project_iam_member.logging_writer,
  ]
}
