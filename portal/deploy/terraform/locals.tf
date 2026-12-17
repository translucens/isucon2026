locals {
  common_labels = {
    project     = "isucon2026-portal"
    environment = var.name
    managed_by  = "terraform"
  }

  required_apis = [
    "run.googleapis.com",
    "compute.googleapis.com",
    "certificatemanager.googleapis.com",
    "sqladmin.googleapis.com",
    "redis.googleapis.com",
    "secretmanager.googleapis.com",
    "artifactregistry.googleapis.com",
    "servicenetworking.googleapis.com",
    "dns.googleapis.com",
    "monitoring.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
  ]

  workloads = toset(["portal", "worker", "notifyloop", "bot", "migrate"])

  # Derive non-overlapping ranges inside var.vpc_cidr (/16):
  # - primary subnet: x.y.0.0/20 (Cloud Run Direct VPC Egress + GCE COS MIGs)
  # - Private Service Access peering range: x.y.16.0/20 (Cloud SQL + Memorystore)
  # - proxy-only subnet: x.y.32.0/23 default (Regional External Application LB Envoy proxies)
  subnet_cidr            = cidrsubnet(var.vpc_cidr, 4, 0)
  psa_cidr               = cidrsubnet(var.vpc_cidr, 4, 1)
  proxy_only_subnet_cidr = var.proxy_only_subnet_cidr != "" ? var.proxy_only_subnet_cidr : cidrsubnet(var.vpc_cidr, 7, 16)
  psa_address            = split("/", local.psa_cidr)[0]
  psa_prefix_len         = tonumber(split("/", local.psa_cidr)[1])
  redis_scheme           = var.redis_transit_encryption_mode == "SERVER_AUTHENTICATION" ? "rediss" : "redis"
  redis_ca_cert          = var.redis_transit_encryption_mode == "SERVER_AUTHENTICATION" ? try(google_redis_instance.portal.server_ca_certs[0].cert, "") : ""
  repository_host        = "${var.region}-docker.pkg.dev"
  repository_url         = "${local.repository_host}/${var.project_id}/${google_artifact_registry_repository.portal.repository_id}/${var.name}"

  # Secret ID mapping: lowercase-hyphenated GCP Secret Manager IDs per env var key.
  secret_id_by_key = {
    for key in toset(var.secret_keys) :
    key => "${var.name}-${replace(lower(key), "_", "-")}"
  }

  # Least-privilege secret distribution per workload:
  # - migrate: DB password only (no app secrets, no bot token, no admin SSH key)
  # - portal: DB password + app secrets (except ISUXPORTAL_DISCORD_BOT_TOKEN) + admin SSH key
  # - worker: DB password + all app secrets (including ISUXPORTAL_DISCORD_BOT_TOKEN when present) + admin SSH key
  # - notifyloop: DB password + app secrets (except ISUXPORTAL_DISCORD_BOT_TOKEN), no admin SSH key
  # - bot: DB password + app secrets (ISUXPORTAL_DISCORD_BOT_TOKEN ONLY when enable_bot=true), no admin SSH key
  workload_secret_keys = {
    portal = [
      for key in var.secret_keys : key
      if key != "ISUXPORTAL_DISCORD_BOT_TOKEN"
    ]
    worker = var.secret_keys
    notifyloop = [
      for key in var.secret_keys : key
      if key != "ISUXPORTAL_DISCORD_BOT_TOKEN"
    ]
    bot = [
      for key in var.secret_keys : key
      if key != "ISUXPORTAL_DISCORD_BOT_TOKEN" || var.enable_bot
    ]
    migrate = []
  }

  # Target sizes for GCE COS MIG services honoring standby, enable_bot, and enable_bot_in_standby.
  mig_services = {
    worker = {
      target_size = var.standby ? 0 : 1
      singleton   = false
      has_ssh_key = true
    }
    notifyloop = {
      target_size = var.standby ? 0 : 1
      singleton   = true
      has_ssh_key = false
    }
    bot = {
      target_size = var.enable_bot && (!var.standby || var.enable_bot_in_standby) ? 1 : 0
      singleton   = true
      has_ssh_key = false
    }
  }

  default_environment = {
    ISUXPORTAL_ADMIN_ONLY             = "1"
    ISUXPORTAL_ADMIN_LOGIN            = "admin"
    ISUXPORTAL_MAX_TEAMS              = "1000"
    ISUXPORTAL_CLOUDFORMATION_STAGING = "1"
  }

  managed_environment = merge(
    {
      PORTAL_LISTEN                          = ":8081"
      PORTAL_NOTIFYLOOP_TARGET               = "https://${var.domain_name}/admin/long_running_check"
      DEFAULT_URL_HOST                       = var.domain_name
      MONITOR_ENV                            = var.name
      GCP_PROJECT                            = var.project_id
      GCP_REGION                             = var.region
      ISUXPORTAL_AVAILABILITY_ZONES          = join(",", var.availability_zones)
      ISUXPORTAL_DATABASE_URL                = "postgres:///${var.application_database}?sslmode=require"
      PGHOST                                 = google_sql_database_instance.portal.private_ip_address
      PGPORT                                 = "5432"
      PGUSER                                 = var.database_user
      REDIS_URL                              = "${local.redis_scheme}://${google_redis_instance.portal.host}:${google_redis_instance.portal.port}/${var.redis_database}"
      ISUXPORTAL_AVATAR_BUCKET               = google_storage_bucket.avatars.name
      ISUXPORTAL_AVATAR_GCS_BUCKET           = google_storage_bucket.avatars.name
      ISUXPORTAL_AVATAR_BASE_PATH            = "avatars/"
      ISUXPORTAL_AVATAR_SIGN_SERVICE_ACCOUNT = google_service_account.workloads["portal"].email
    },
    var.redis_transit_encryption_mode == "SERVER_AUTHENTICATION" ? {
      REDIS_CA_CERT = local.redis_ca_cert
    } : {},
  )

  app_environment = merge(
    local.default_environment,
    var.environment,
    local.managed_environment,
  )

  migrate_environment = {
    GCP_PROJECT             = var.project_id
    GCP_REGION              = var.region
    MONITOR_ENV             = var.name
    ISUXPORTAL_DATABASE_URL = local.managed_environment.ISUXPORTAL_DATABASE_URL
    PGHOST                  = local.managed_environment.PGHOST
    PGPORT                  = local.managed_environment.PGPORT
    PGUSER                  = local.managed_environment.PGUSER
  }

  # Non-secret deployment metadata published to gs://<config-bucket>/infra.json for deploy.sh.
  infra_config = {
    projectId          = var.project_id
    name               = var.name
    region             = var.region
    availabilityZones  = var.availability_zones
    zoneCount          = length(var.availability_zones)
    repository         = local.repository_url
    configBucket       = google_storage_bucket.config.name
    portalService      = google_cloud_run_v2_service.portal.name
    migrateJob         = google_cloud_run_v2_job.migrate.name
    standby            = var.standby
    enableBot          = var.enable_bot
    enableBotInStandby = var.enable_bot_in_standby
    portalDesiredCount = var.portal_desired_count
    secretKeys         = var.secret_keys
    migs = {
      for svc, cfg in local.mig_services : svc => {
        name       = google_compute_region_instance_group_manager.services[svc].name
        targetSize = cfg.target_size
        singleton  = cfg.singleton
        releaseUri = "gs://${google_storage_bucket.config.name}/releases/${svc}.json"
      }
    }
    environment = local.app_environment
  }
}
