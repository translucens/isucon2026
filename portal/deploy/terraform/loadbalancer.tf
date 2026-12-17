resource "google_compute_global_address" "portal" {
  name         = "${var.name}-lb-ip"
  project      = var.project_id
  address_type = "EXTERNAL"
  ip_version   = "IPV4"

  depends_on = [google_project_service.apis]
}

resource "google_compute_region_network_endpoint_group" "portal" {
  name                  = "${var.name}-portal-neg"
  project               = var.project_id
  region                = var.region
  network_endpoint_type = "SERVERLESS"

  cloud_run {
    service = google_cloud_run_v2_service.portal.name
  }
}

resource "google_compute_security_policy" "portal" {
  count = var.enable_cloud_armor ? 1 : 0

  name        = "${var.name}-armor"
  project     = var.project_id
  description = "Cloud Armor security policy for ${var.name} portal"

  adaptive_protection_config {
    layer_7_ddos_defense_config {
      enable = true
    }
  }

  rule {
    action   = "allow"
    priority = 2147483647
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    description = "Default allow rule"
  }

  depends_on = [google_project_service.apis]
}

resource "google_compute_backend_service" "portal" {
  name                  = "${var.name}-backend"
  project               = var.project_id
  protocol              = "HTTP"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  security_policy       = var.enable_cloud_armor ? google_compute_security_policy.portal[0].id : null

  backend {
    group = google_compute_region_network_endpoint_group.portal.id
  }

  log_config {
    enable      = true
    sample_rate = 1.0
  }
}

resource "google_compute_url_map" "portal" {
  name            = "${var.name}-url-map"
  project         = var.project_id
  default_service = google_compute_backend_service.portal.id
}

resource "google_compute_ssl_policy" "portal" {
  name            = "${var.name}-ssl-policy"
  project         = var.project_id
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"

  depends_on = [google_project_service.apis]
}

resource "google_compute_managed_ssl_certificate" "portal" {
  count = var.existing_certificate_id == "" ? 1 : 0

  name    = "${var.name}-cert"
  project = var.project_id

  managed {
    domains = [var.domain_name]
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [google_project_service.apis]
}

locals {
  ssl_certificate_id = (
    var.existing_certificate_id != ""
    ? var.existing_certificate_id
    : google_compute_managed_ssl_certificate.portal[0].id
  )
}

resource "google_compute_target_https_proxy" "portal" {
  name             = "${var.name}-https-proxy"
  project          = var.project_id
  url_map          = google_compute_url_map.portal.id
  ssl_certificates = [local.ssl_certificate_id]
  ssl_policy       = google_compute_ssl_policy.portal.id
}

resource "google_compute_global_forwarding_rule" "https" {
  name                  = "${var.name}-https-rule"
  project               = var.project_id
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_protocol           = "TCP"
  port_range            = "443"
  ip_address            = google_compute_global_address.portal.id
  target                = google_compute_target_https_proxy.portal.id
}

# HTTP (80) -> HTTPS (443) permanent redirect.
resource "google_compute_url_map" "http_redirect" {
  name    = "${var.name}-http-redirect"
  project = var.project_id

  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

resource "google_compute_target_http_proxy" "http_redirect" {
  name    = "${var.name}-http-proxy"
  project = var.project_id
  url_map = google_compute_url_map.http_redirect.id
}

resource "google_compute_global_forwarding_rule" "http" {
  name                  = "${var.name}-http-rule"
  project               = var.project_id
  load_balancing_scheme = "EXTERNAL_MANAGED"
  ip_protocol           = "TCP"
  port_range            = "80"
  ip_address            = google_compute_global_address.portal.id
  target                = google_compute_target_http_proxy.http_redirect.id
}

# Optional Cloud DNS A record (omitted when dns_management == "external").
resource "google_dns_record_set" "portal" {
  count = var.dns_management == "cloud_dns" ? 1 : 0

  project      = var.project_id
  managed_zone = var.cloud_dns_zone_name
  name         = "${trimsuffix(var.domain_name, ".")}."
  type         = "A"
  ttl          = 300
  rrdatas      = [google_compute_global_address.portal.address]

  depends_on = [google_project_service.apis]
}
