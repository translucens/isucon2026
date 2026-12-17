resource "random_password" "db_password" {
  length  = 32
  special = false
}

resource "google_sql_database_instance" "portal" {
  name                = "${var.name}-pg"
  project             = var.project_id
  region              = var.region
  database_version    = "POSTGRES_17"
  deletion_protection = var.deletion_protection

  settings {
    tier              = var.database_tier
    availability_type = "REGIONAL"
    disk_type         = "PD_SSD"
    disk_size         = var.database_disk_size_gb
    disk_autoresize   = true
    user_labels       = local.common_labels

    ip_configuration {
      ipv4_enabled                                  = false
      private_network                               = google_compute_network.portal.id
      enable_private_path_for_google_cloud_services = true
      ssl_mode                                      = "ENCRYPTED_ONLY"
    }

    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
      start_time                     = "18:00"
      transaction_log_retention_days = 7

      backup_retention_settings {
        retained_backups = 14
        retention_unit   = "COUNT"
      }
    }

    maintenance_window {
      day          = 7
      hour         = 19
      update_track = "stable"
    }

    insights_config {
      query_insights_enabled = true
    }
  }

  depends_on = [
    google_project_service.apis,
    google_service_networking_connection.private_vpc_connection,
  ]
}

resource "google_sql_database" "portal" {
  name     = var.application_database
  project  = var.project_id
  instance = google_sql_database_instance.portal.name
}

resource "google_sql_user" "portal" {
  name     = var.database_user
  project  = var.project_id
  instance = google_sql_database_instance.portal.name
  password = random_password.db_password.result
}

resource "google_redis_instance" "portal" {
  name                    = "${var.name}-redis"
  project                 = var.project_id
  region                  = var.region
  tier                    = var.redis_tier
  memory_size_gb          = var.redis_memory_size_gb
  location_id             = var.availability_zones[0]
  alternative_location_id = var.redis_tier == "STANDARD_HA" ? var.availability_zones[1] : null
  redis_version           = "REDIS_7_2"
  authorized_network      = google_compute_network.portal.id
  connect_mode            = "PRIVATE_SERVICE_ACCESS"
  transit_encryption_mode = var.redis_transit_encryption_mode
  display_name            = "${var.name} portal session and dashboard cache"

  persistence_config {
    persistence_mode    = "RDB"
    rdb_snapshot_period = "TWENTY_FOUR_HOURS"
  }

  maintenance_policy {
    weekly_maintenance_window {
      day = "SUNDAY"
      start_time {
        hours   = 19
        minutes = 0
      }
    }
  }

  depends_on = [
    google_project_service.apis,
    google_service_networking_connection.private_vpc_connection,
  ]
}
