locals {
  secret_project_id = coalesce(var.token_secret_project_id, var.project_id)

  create_service_account = var.create_service_account
  service_account_email = (
    local.create_service_account
    ? google_service_account.worker[0].email
    : var.service_account_email
  )
  service_account_id = trimsuffix(substr(var.name, 0, 30), "-")

  max_unavailable_fixed = coalesce(var.max_unavailable_fixed, max(1, length(var.zones)))

  labels = merge(
    {
      project     = "isucon2026"
      environment = var.environment
      component   = "supervisor"
      managed_by  = "terraform"
    },
    var.labels,
  )

  scale_flag   = var.benchmark_scale == null ? "" : " --scale ${var.benchmark_scale}"
  timeout_flag = var.benchmark_timeout == null ? "" : " --timeout ${var.benchmark_timeout}"
  extra_flags  = "${local.scale_flag}${local.timeout_flag}"

  has_target_overrides = length(var.target_overrides) > 0
  use_bench_proxy      = local.has_target_overrides || var.require_router_registration

  override_cases = [
    for addr in sort(keys(var.target_overrides)) :
    "  '${addr}') exec /usr/local/bin/isureal-bench \"$@\" --target '${var.target_overrides[addr].target}' --host '${var.target_overrides[addr].host}' --target-port 8080${local.extra_flags} ;;"
  ]

  bench_proxy_script = (
    local.has_target_overrides
    ? join("\n", concat(
      ["#!/bin/sh", "set -eu", "case \"$ISUXBENCH_TARGET\" in"],
      local.override_cases,
      ["  *) echo 'No Router route for the selected app' >&2; exit 2 ;;", "esac"],
    ))
    : (
      var.require_router_registration
      ? join("\n", [
        "#!/bin/sh",
        "set -eu",
        "if [ \"$${1:-}\" != \"--host\" ] || [ -z \"$${2:-}\" ]; then echo \"Router registration required\" >&2; exit 2; fi",
        "exec /usr/local/bin/isureal-bench \"$@\" --target-port 8080${local.extra_flags}",
      ])
      : "#!/bin/sh\nexec /usr/local/bin/isureal-bench \"$@\" --target-port 8080${local.extra_flags}"
    )
  )

  direct_command = "/usr/local/bin/isureal-bench --target-port 8080${local.extra_flags}"

  cloud_init = templatefile("${path.module}/templates/cloud-init.yaml.tftpl", {
    image_quoted            = "'${var.image}'"
    secret_project_quoted   = "'${local.secret_project_id}'"
    secret_id_quoted        = "'${var.token_secret_id}'"
    secret_version_quoted   = "'${var.token_secret_version}'"
    secret_json_key_quoted  = "'${var.token_secret_json_key == null ? "" : var.token_secret_json_key}'"
    portal_endpoint         = var.portal_endpoint
    instance_name           = var.instance_name
    hard_timeout            = var.hard_timeout
    team_id                 = var.team_id
    benchmark_images        = var.benchmark_images
    benchmark_image_digests = var.benchmark_image_digests
    use_bench_proxy         = local.use_bench_proxy
    bench_proxy_script      = local.bench_proxy_script
    direct_command          = local.direct_command
  })
}

resource "google_service_account" "worker" {
  count = local.create_service_account ? 1 : 0

  project      = var.project_id
  account_id   = local.service_account_id
  display_name = "ISUCON 2026 Supervisor (${var.name})"
}

resource "google_secret_manager_secret_iam_member" "token_accessor" {
  count = local.create_service_account ? 1 : 0

  project   = local.secret_project_id
  secret_id = var.token_secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${local.service_account_email}"
}

resource "google_project_iam_member" "logging_writer" {
  count = local.create_service_account ? 1 : 0

  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${local.service_account_email}"
}

resource "google_project_iam_member" "monitoring_writer" {
  count = local.create_service_account ? 1 : 0

  project = var.project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${local.service_account_email}"
}

resource "google_artifact_registry_repository_iam_member" "image_reader" {
  count = local.create_service_account && var.artifact_registry_repository != null ? 1 : 0

  project    = var.artifact_registry_repository.project
  location   = var.artifact_registry_repository.location
  repository = var.artifact_registry_repository.repository
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${local.service_account_email}"
}

resource "google_compute_instance_template" "worker" {
  project      = var.project_id
  region       = var.region
  name_prefix  = "${var.name}-"
  machine_type = var.machine_type
  tags         = var.network_tags
  labels       = local.labels

  disk {
    source_image = var.cos_image
    disk_type    = var.boot_disk_type
    disk_size_gb = var.boot_disk_size_gb
    auto_delete  = true
    boot         = true
  }

  network_interface {
    network    = var.network
    subnetwork = var.subnetwork

    dynamic "access_config" {
      for_each = var.assign_public_ip ? [1] : []
      content {
        network_tier = "PREMIUM"
      }
    }
  }

  metadata = {
    user-data                 = local.cloud_init
    google-logging-enabled    = "true"
    google-monitoring-enabled = "true"
    block-project-ssh-keys    = "true"
  }

  service_account {
    email  = local.service_account_email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_region_instance_group_manager" "pool" {
  project                          = var.project_id
  name                             = var.name
  region                           = var.region
  base_instance_name               = var.name
  distribution_policy_zones        = var.zones
  distribution_policy_target_shape = "EVEN"
  target_size                      = var.desired_count
  wait_for_instances               = false

  version {
    name              = "primary"
    instance_template = google_compute_instance_template.worker.self_link
  }

  update_policy {
    type                  = "PROACTIVE"
    minimal_action        = "REPLACE"
    replacement_method    = "RECREATE"
    max_surge_fixed       = var.max_surge_fixed
    max_unavailable_fixed = local.max_unavailable_fixed
  }

  depends_on = [
    google_secret_manager_secret_iam_member.token_accessor,
    google_project_iam_member.logging_writer,
    google_project_iam_member.monitoring_writer,
    google_artifact_registry_repository_iam_member.image_reader,
  ]
}
