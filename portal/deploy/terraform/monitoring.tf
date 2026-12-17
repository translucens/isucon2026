resource "google_monitoring_notification_channel" "email" {
  count = var.alert_email_address != "" ? 1 : 0

  project      = var.project_id
  display_name = "${var.name} portal alerts"
  type         = "email"

  labels = {
    email_address = var.alert_email_address
  }

  depends_on = [google_project_service.apis]
}

locals {
  notification_channels = concat(
    var.alert_notification_channels,
    var.alert_email_address != "" ? [google_monitoring_notification_channel.email[0].name] : [],
  )
}

resource "google_monitoring_alert_policy" "lb_5xx" {
  project               = var.project_id
  display_name          = "${var.name}-lb-5xx"
  combiner              = "OR"
  notification_channels = local.notification_channels

  conditions {
    display_name = "Portal Load Balancer 5xx count >= 10"

    condition_threshold {
      filter          = "metric.type=\"loadbalancing.googleapis.com/https/external/regional/request_count\" AND resource.type=\"http_external_regional_lb_rule\" AND resource.label.url_map_name=\"${google_compute_region_url_map.portal.name}\" AND metric.label.response_code_class=\"500\""
      duration        = "120s"
      comparison      = "COMPARISON_GT"
      threshold_value = 9

      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_SUM"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "cloud_run_latency" {
  project               = var.project_id
  display_name          = "${var.name}-portal-latency"
  combiner              = "OR"
  notification_channels = local.notification_channels

  conditions {
    display_name = "Portal Cloud Run p95 latency > 2000ms"

    condition_threshold {
      filter          = "metric.type=\"run.googleapis.com/request_latencies\" AND resource.type=\"cloud_run_revision\" AND resource.label.service_name=\"${google_cloud_run_v2_service.portal.name}\""
      duration        = "300s"
      comparison      = "COMPARISON_GT"
      threshold_value = 2000

      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_PERCENTILE_95"
        cross_series_reducer = "REDUCE_MAX"
      }
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "cloud_run_instances" {
  project               = var.project_id
  display_name          = "${var.name}-portal-instances"
  combiner              = "OR"
  notification_channels = local.notification_channels

  conditions {
    display_name = "Portal Cloud Run active instances below desired count"

    condition_threshold {
      filter          = "metric.type=\"run.googleapis.com/container/instance_count\" AND resource.type=\"cloud_run_revision\" AND resource.label.service_name=\"${google_cloud_run_v2_service.portal.name}\" AND metric.label.state=\"active\""
      duration        = "120s"
      comparison      = "COMPARISON_LT"
      threshold_value = var.portal_desired_count

      aggregations {
        alignment_period     = "60s"
        per_series_aligner   = "ALIGN_MIN"
        cross_series_reducer = "REDUCE_SUM"
      }
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "cloud_sql_cpu" {
  project               = var.project_id
  display_name          = "${var.name}-cloud-sql-cpu"
  combiner              = "OR"
  notification_channels = local.notification_channels

  conditions {
    display_name = "Cloud SQL CPU utilization > 85%"

    condition_threshold {
      filter          = "metric.type=\"cloudsql.googleapis.com/database/cpu/utilization\" AND resource.type=\"cloudsql_database\" AND resource.label.database_id=\"${var.project_id}:${google_sql_database_instance.portal.name}\""
      duration        = "300s"
      comparison      = "COMPARISON_GT"
      threshold_value = 0.85

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_monitoring_alert_policy" "cloud_sql_memory" {
  project               = var.project_id
  display_name          = "${var.name}-cloud-sql-memory"
  combiner              = "OR"
  notification_channels = local.notification_channels

  conditions {
    display_name = "Cloud SQL memory utilization > 85%"

    condition_threshold {
      filter          = "metric.type=\"cloudsql.googleapis.com/database/memory/utilization\" AND resource.type=\"cloudsql_database\" AND resource.label.database_id=\"${var.project_id}:${google_sql_database_instance.portal.name}\""
      duration        = "300s"
      comparison      = "COMPARISON_GT"
      threshold_value = 0.85

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }

  depends_on = [google_project_service.apis]
}
