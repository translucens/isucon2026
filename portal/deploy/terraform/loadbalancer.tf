resource "google_compute_address" "portal" {
  name         = "${var.name}-lb-ip"
  project      = var.project_id
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"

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

resource "google_compute_region_security_policy" "portal" {
  count = var.enable_cloud_armor ? 1 : 0

  name        = "${var.name}-armor"
  project     = var.project_id
  region      = var.region
  type        = "CLOUD_ARMOR"
  description = "Regional Cloud Armor security policy for ${var.name} portal"

  rules {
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

# security_policy on google_compute_region_backend_service requires google-beta in provider v6.x.
resource "google_compute_region_backend_service" "portal" {
  provider = google-beta

  name                  = "${var.name}-backend"
  project               = var.project_id
  region                = var.region
  protocol              = "HTTP"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  security_policy       = var.enable_cloud_armor ? google_compute_region_security_policy.portal[0].id : null

  backend {
    group = google_compute_region_network_endpoint_group.portal.id
  }

  log_config {
    enable      = true
    sample_rate = 1.0
  }
}

resource "google_compute_region_url_map" "portal" {
  name            = "${var.name}-url-map"
  project         = var.project_id
  region          = var.region
  default_service = google_compute_region_backend_service.portal.id
}

resource "google_compute_region_ssl_policy" "portal" {
  name            = "${var.name}-ssl-policy"
  project         = var.project_id
  region          = var.region
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"

  depends_on = [google_project_service.apis]
}

# Regional Google-managed certificates require Certificate Manager with DNS authorization.
resource "google_certificate_manager_dns_authorization" "portal" {
  count = var.existing_certificate_id == "" ? 1 : 0

  name        = "${var.name}-dns-auth"
  project     = var.project_id
  location    = var.region
  domain      = var.domain_name
  description = "Regional DNS authorization for ${var.domain_name}"

  depends_on = [google_project_service.apis]
}

resource "google_certificate_manager_certificate" "portal" {
  count = var.existing_certificate_id == "" ? 1 : 0

  name        = "${var.name}-cert"
  project     = var.project_id
  location    = var.region
  description = "Regional Google-managed certificate for ${var.domain_name}"

  managed {
    domains            = [var.domain_name]
    dns_authorizations = [google_certificate_manager_dns_authorization.portal[0].id]
  }

  lifecycle {
    create_before_destroy = true
  }

  depends_on = [google_project_service.apis]
}

locals {
  use_existing_compute_ssl_cert = (
    var.existing_certificate_id != "" &&
    can(regex("/regions/[^/]+/sslCertificates/", var.existing_certificate_id))
  )

  certificate_manager_certificate_id = (
    local.use_existing_compute_ssl_cert
    ? null
    : (
      var.existing_certificate_id != ""
      ? (
        startswith(var.existing_certificate_id, "//certificatemanager.googleapis.com/")
        ? var.existing_certificate_id
        : "//certificatemanager.googleapis.com/${var.existing_certificate_id}"
      )
      : "//certificatemanager.googleapis.com/${google_certificate_manager_certificate.portal[0].id}"
    )
  )

  ssl_certificate_id = (
    local.use_existing_compute_ssl_cert
    ? var.existing_certificate_id
    : local.certificate_manager_certificate_id
  )
}

resource "google_compute_region_target_https_proxy" "portal" {
  name                             = "${var.name}-https-proxy"
  project                          = var.project_id
  region                           = var.region
  url_map                          = google_compute_region_url_map.portal.id
  ssl_certificates                 = local.use_existing_compute_ssl_cert ? [var.existing_certificate_id] : null
  certificate_manager_certificates = local.use_existing_compute_ssl_cert ? null : [local.certificate_manager_certificate_id]
  ssl_policy                       = google_compute_region_ssl_policy.portal.id
}

resource "google_compute_forwarding_rule" "https" {
  name                  = "${var.name}-https-rule"
  project               = var.project_id
  region                = var.region
  load_balancing_scheme = "EXTERNAL_MANAGED"
  network_tier          = "PREMIUM"
  network               = google_compute_network.portal.id
  ip_protocol           = "TCP"
  port_range            = "443"
  ip_address            = google_compute_address.portal.id
  target                = google_compute_region_target_https_proxy.portal.id

  depends_on = [google_compute_subnetwork.proxy_only]
}

# HTTP (80) -> HTTPS (443) permanent redirect.
resource "google_compute_region_url_map" "http_redirect" {
  name    = "${var.name}-http-redirect"
  project = var.project_id
  region  = var.region

  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

resource "google_compute_region_target_http_proxy" "http_redirect" {
  name    = "${var.name}-http-proxy"
  project = var.project_id
  region  = var.region
  url_map = google_compute_region_url_map.http_redirect.id
}

resource "google_compute_forwarding_rule" "http" {
  name                  = "${var.name}-http-rule"
  project               = var.project_id
  region                = var.region
  load_balancing_scheme = "EXTERNAL_MANAGED"
  network_tier          = "PREMIUM"
  network               = google_compute_network.portal.id
  ip_protocol           = "TCP"
  port_range            = "80"
  ip_address            = google_compute_address.portal.id
  target                = google_compute_region_target_http_proxy.http_redirect.id

  depends_on = [google_compute_subnetwork.proxy_only]
}

# Optional Cloud DNS A record (omitted when dns_management == "external").
resource "google_dns_record_set" "portal" {
  count = var.dns_management == "cloud_dns" ? 1 : 0

  project      = var.project_id
  managed_zone = var.cloud_dns_zone_name
  name         = "${trimsuffix(var.domain_name, ".")}."
  type         = "A"
  ttl          = 300
  rrdatas      = [google_compute_address.portal.address]

  depends_on = [google_project_service.apis]
}

# Optional Cloud DNS authorization record for regional Certificate Manager (omitted when external or reusing an existing certificate).
resource "google_dns_record_set" "cert_dns_auth" {
  count = var.dns_management == "cloud_dns" && var.existing_certificate_id == "" ? 1 : 0

  project      = var.project_id
  managed_zone = var.cloud_dns_zone_name
  name         = google_certificate_manager_dns_authorization.portal[0].dns_resource_record[0].name
  type         = google_certificate_manager_dns_authorization.portal[0].dns_resource_record[0].type
  ttl          = 300
  rrdatas      = [google_certificate_manager_dns_authorization.portal[0].dns_resource_record[0].data]

  depends_on = [google_project_service.apis]
}
