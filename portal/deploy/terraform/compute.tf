# --- Portal Web Service (Cloud Run v2) ---

resource "google_cloud_run_v2_service" "portal" {
  name                = "${var.name}-portal"
  project             = var.project_id
  location            = var.region
  ingress             = "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"
  deletion_protection = false

  template {
    service_account = google_service_account.workloads["portal"].email
    timeout         = "60s"

    scaling {
      min_instance_count = var.portal_desired_count
      max_instance_count = var.portal_max_count
    }

    vpc_access {
      egress = "ALL_TRAFFIC"

      network_interfaces {
        network    = google_compute_network.portal.id
        subnetwork = google_compute_subnetwork.portal.id
      }
    }

    containers {
      name  = "portal"
      image = var.initial_image
      args  = ["portal"]

      ports {
        container_port = 8081
      }

      resources {
        limits = {
          cpu    = var.portal_cpu
          memory = var.portal_memory
        }
        cpu_idle          = false
        startup_cpu_boost = true
      }

      startup_probe {
        initial_delay_seconds = 5
        period_seconds        = 10
        timeout_seconds       = 5
        failure_threshold     = 6

        http_get {
          path = "/site/sha"
          port = 8081
        }
      }

      liveness_probe {
        period_seconds    = 15
        timeout_seconds   = 5
        failure_threshold = 3

        http_get {
          path = "/site/sha"
          port = 8081
        }
      }

      dynamic "env" {
        for_each = local.app_environment
        content {
          name  = env.key
          value = env.value
        }
      }

      env {
        name = "PGPASSWORD"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.db_password.secret_id
            version = "latest"
          }
        }
      }

      env {
        name = "ISUXPORTAL_ADMIN_SSH_PRIVATE_KEY"
        value_source {
          secret_key_ref {
            secret  = google_secret_manager_secret.admin_ssh_key.secret_id
            version = "latest"
          }
        }
      }

      dynamic "env" {
        for_each = toset(local.workload_secret_keys["portal"])
        content {
          name = env.value
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.application[env.value].secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [
      client,
      client_version,
      template[0].containers[0].image,
    ]
  }

  depends_on = [
    google_project_service.apis,
    google_secret_manager_secret_iam_member.db_password,
    google_secret_manager_secret_iam_member.application,
    google_secret_manager_secret_iam_member.admin_ssh_key,
    google_secret_manager_secret_version.db_password,
  ]
}

# Public traffic enters only via Regional External Application LB (enforced by ingress above).
resource "google_cloud_run_v2_service_iam_member" "portal_public_invoker" {
  project  = var.project_id
  location = var.region
  name     = google_cloud_run_v2_service.portal.name
  role     = "roles/run.invoker"
  member   = "allUsers"
}

# --- Database Migration Job (Cloud Run v2 Job) ---
# Receives ONLY DB credentials (PGPASSWORD) and optional rehearsal snapshot read access.
resource "google_cloud_run_v2_job" "migrate" {
  name                = "${var.name}-migrate"
  project             = var.project_id
  location            = var.region
  deletion_protection = false

  template {
    task_count = 1

    template {
      service_account = google_service_account.workloads["migrate"].email
      max_retries     = 0
      timeout         = "600s"

      vpc_access {
        egress = "ALL_TRAFFIC"

        network_interfaces {
          network    = google_compute_network.portal.id
          subnetwork = google_compute_subnetwork.portal.id
        }
      }

      containers {
        name  = "migrate"
        image = var.initial_image
        args  = ["migrate"]

        resources {
          limits = {
            cpu    = var.migrate_cpu
            memory = var.migrate_memory
          }
        }

        dynamic "env" {
          for_each = local.migrate_environment
          content {
            name  = env.key
            value = env.value
          }
        }

        env {
          name = "PGPASSWORD"
          value_source {
            secret_key_ref {
              secret  = google_secret_manager_secret.db_password.secret_id
              version = "latest"
            }
          }
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [
      client,
      client_version,
      template[0].template[0].containers[0].image,
    ]
  }

  depends_on = [
    google_project_service.apis,
    google_secret_manager_secret_iam_member.db_password,
    google_secret_manager_secret_version.db_password,
  ]
}

# --- Background Services (worker, notifyloop, bot) on GCE COS Regional MIGs ---

locals {
  mig_secret_map = {
    for svc, cfg in local.mig_services : svc => merge(
      {
        PGPASSWORD = google_secret_manager_secret.db_password.secret_id
      },
      cfg.has_ssh_key ? {
        ISUXPORTAL_ADMIN_SSH_PRIVATE_KEY = google_secret_manager_secret.admin_ssh_key.secret_id
      } : {},
      {
        for key in local.workload_secret_keys[svc] :
        key => google_secret_manager_secret.application[key].secret_id
      }
    )
  }

  mig_cloud_init = {
    for svc, cfg in local.mig_services : svc => join("\n", [
      "#cloud-config",
      "write_files:",
      "  - path: /var/lib/portal/env.list",
      "    permissions: '0644'",
      "    content: |",
      join("\n", [
        for k in sort(keys(local.app_environment)) :
        "      ${k}=${local.app_environment[k]}"
        if k != "REDIS_CA_CERT"
      ]),
      "  - path: /var/lib/portal/secrets.list",
      "    permissions: '0644'",
      "    content: |",
      join("\n", [
        for k in sort(keys(local.mig_secret_map[svc])) :
        "      ${k}=${local.mig_secret_map[svc][k]}"
      ]),
      "  - path: /var/lib/portal/run-service.sh",
      "    permissions: '0755'",
      "    content: |",
      "      #!/bin/bash",
      "      set -euo pipefail",
      "      umask 077",
      "      SERVICE=${svc}",
      "      PROJECT=${var.project_id}",
      "      REGION=${var.region}",
      "      CONFIG_BUCKET=${google_storage_bucket.config.name}",
      "      TOKEN=$(curl -fsSL -H 'Metadata-Flavor: Google' 'http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token' | sed -n 's/.*\"access_token\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p')",
      "      RELEASE_JSON=$(curl -fsSL -H \"Authorization: Bearer $${TOKEN}\" \"https://storage.googleapis.com/storage/v1/b/$${CONFIG_BUCKET}/o/releases%2F$${SERVICE}.json?alt=media\")",
      "      IMAGE=$(printf '%s' \"$${RELEASE_JSON}\" | sed -n 's/.*\"image\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p')",
      "      if [ -z \"$${IMAGE}\" ]; then echo 'release image is empty' >&2; exit 1; fi",
      "      HOME=/var/lib/portal docker-credential-gcr configure-docker --registries=\"$${REGION}-docker.pkg.dev\"",
      "      HOME=/var/lib/portal docker pull \"$${IMAGE}\"",
      "      DOCKER_ARGS=(--rm --name \"portal-$${SERVICE}\" --init --read-only --tmpfs /tmp:rw,noexec,nosuid,size=64m --user 1000 --log-driver=gcplogs --env-file /var/lib/portal/env.list)",
      "      REDIS_CA_CERT_B64=${base64encode(local.redis_ca_cert)}",
      "      if [ -n \"$${REDIS_CA_CERT_B64}\" ]; then",
      "        REDIS_CA_CERT=$(printf '%s' \"$${REDIS_CA_CERT_B64}\" | base64 -d)",
      "        export REDIS_CA_CERT",
      "        DOCKER_ARGS+=(-e REDIS_CA_CERT)",
      "      fi",
      "      while IFS='=' read -r env_name secret_id; do",
      "        [ -z \"$${env_name}\" ] && continue",
      "        b64=$(curl -fsSL -H \"Authorization: Bearer $${TOKEN}\" \"https://secretmanager.googleapis.com/v1/projects/$${PROJECT}/secrets/$${secret_id}/versions/latest:access\" | sed -n 's/.*\"data\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p')",
      "        val=$(printf '%s' \"$${b64}\" | base64 -d)",
      "        export \"$${env_name}=$${val}\"",
      "        DOCKER_ARGS+=(-e \"$${env_name}\")",
      "      done < /var/lib/portal/secrets.list",
      "      exec docker run \"$${DOCKER_ARGS[@]}\" \"$${IMAGE}\" \"$${SERVICE}\"",
      "  - path: /etc/systemd/system/portal-${svc}.service",
      "    permissions: '0644'",
      "    content: |",
      "      [Unit]",
      "      Description=ISUCON Portal ${svc}",
      "      Wants=network-online.target docker.service",
      "      After=network-online.target docker.service",
      "      [Service]",
      "      Restart=always",
      "      RestartSec=5",
      "      TimeoutStopSec=70",
      "      ExecStart=/bin/bash /var/lib/portal/run-service.sh",
      "      ExecStop=/usr/bin/docker stop -t 60 portal-${svc}",
      "      [Install]",
      "      WantedBy=multi-user.target",
      "runcmd:",
      "  - systemctl daemon-reload",
      "  - systemctl enable --now portal-${svc}.service",
    ])
  }
}

resource "google_compute_instance_template" "services" {
  for_each = local.mig_services

  name_prefix  = "${var.name}-${each.key}-"
  project      = var.project_id
  region       = var.region
  machine_type = var.worker_machine_type
  tags         = ["${var.name}-mig", "${var.name}-${each.key}"]

  disk {
    source_image = "projects/cos-cloud/global/images/family/cos-stable"
    auto_delete  = true
    boot         = true
    disk_type    = "pd-balanced"
    disk_size_gb = 20
  }

  # Private IP only: all outbound internet traffic uses Cloud NAT static IPs.
  network_interface {
    network    = google_compute_network.portal.id
    subnetwork = google_compute_subnetwork.portal.id
  }

  service_account {
    email  = google_service_account.workloads[each.key].email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  metadata = {
    google-logging-enabled    = "true"
    google-monitoring-enabled = "true"
    enable-oslogin            = "TRUE"
    user-data                 = local.mig_cloud_init[each.key]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [google_project_service.apis]
}

resource "google_compute_region_instance_group_manager" "services" {
  for_each = local.mig_services

  name                      = "${var.name}-${each.key}-mig"
  project                   = var.project_id
  region                    = var.region
  base_instance_name        = "${var.name}-${each.key}"
  target_size               = each.value.target_size
  distribution_policy_zones = var.availability_zones

  distribution_policy_target_shape = each.value.singleton ? "ANY_SINGLE_ZONE" : "EVEN"

  version {
    name              = "primary"
    instance_template = google_compute_instance_template.services[each.key].id
  }

  # Singleton services (bot, notifyloop) enforce max_surge_fixed = 0 so two instances
  # never run simultaneously during rolling updates. Regional MIGs require non-zero
  # max_unavailable_fixed / max_surge_fixed to be >= number of distribution zones.
  update_policy {
    type                         = "PROACTIVE"
    instance_redistribution_type = each.value.singleton ? "NONE" : "PROACTIVE"
    minimal_action               = "REPLACE"
    replacement_method           = "SUBSTITUTE"
    max_surge_fixed              = each.value.singleton ? 0 : length(var.availability_zones)
    max_unavailable_fixed        = each.value.singleton ? length(var.availability_zones) : 0
  }

  depends_on = [
    google_compute_router_nat.portal,
    google_secret_manager_secret_iam_member.db_password,
    google_secret_manager_secret_iam_member.application,
  ]
}
