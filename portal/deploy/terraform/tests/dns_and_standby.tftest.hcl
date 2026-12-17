mock_provider "google" {
  mock_resource "google_compute_network" {
    defaults = {
      id        = "projects/isucon-portal-test/global/networks/portal-test-vpc"
      self_link = "https://www.googleapis.com/compute/v1/projects/isucon-portal-test/global/networks/portal-test-vpc"
    }
  }

  mock_resource "google_compute_subnetwork" {
    defaults = {
      id        = "projects/isucon-portal-test/regions/asia-northeast1/subnetworks/portal-test-subnet"
      self_link = "https://www.googleapis.com/compute/v1/projects/isucon-portal-test/regions/asia-northeast1/subnetworks/portal-test-subnet"
    }
  }

  mock_resource "google_sql_database_instance" {
    defaults = {
      private_ip_address = "10.26.16.5"
      connection_name    = "isucon-portal-test:asia-northeast1:portal-test-pg"
    }
  }

  mock_resource "google_redis_instance" {
    defaults = {
      host = "10.26.16.10"
      port = 6379
    }
  }

  mock_resource "google_compute_global_address" {
    defaults = {
      address = "34.111.222.33"
    }
  }

  mock_resource "google_compute_address" {
    defaults = {
      address   = "34.84.10.20"
      self_link = "https://www.googleapis.com/compute/v1/projects/isucon-portal-test/regions/asia-northeast1/addresses/nat"
    }
  }

  mock_resource "google_service_account" {
    defaults = {
      email = "mock-sa@isucon-portal-test.iam.gserviceaccount.com"
      name  = "projects/isucon-portal-test/serviceAccounts/mock-sa@isucon-portal-test.iam.gserviceaccount.com"
    }
  }
}

mock_provider "random" {}

variables {
  project_id         = "isucon-portal-test"
  name               = "portal-test"
  region             = "asia-northeast1"
  domain_name        = "portal.example.com"
  github_repository  = "isucon/isucon2026"
  github_environment = "portal-production"
  secret_keys = [
    "ISUXPORTAL_SESSION_SECRET",
    "ISUXPORTAL_BYPASS_SECRET",
    "ISUXPORTAL_CHECKER_SECRET",
    "ISUXPORTAL_BENCH_TOKEN",
    "ISUXPORTAL_ADMIN_PASSWORD",
    "ISUXPORTAL_GITHUB_CLIENT_SECRET",
    "ISUXPORTAL_DISCORD_CLIENT_SECRET",
    "ISUXPORTAL_DISCORD_BOT_TOKEN",
  ]
}

run "external_dns_existing_cert_and_standby" {
  command = plan

  variables {
    dns_management          = "external"
    existing_certificate_id = "projects/isucon-portal-test/global/sslCertificates/existing-cert"
    standby                 = true
    enable_bot              = true
    enable_bot_in_standby   = false
    nat_ip_count            = 1
    portal_desired_count    = 1
    enable_cloud_armor      = false
    alert_email_address     = "ops@example.com"
  }

  assert {
    condition     = length(google_dns_record_set.portal) == 0
    error_message = "External DNS mode must not create Cloud DNS records."
  }

  assert {
    condition     = length(google_compute_managed_ssl_certificate.portal) == 0
    error_message = "Existing certificate mode must not create a new managed SSL certificate."
  }

  assert {
    condition     = google_compute_target_https_proxy.portal.ssl_certificates[0] == "projects/isucon-portal-test/global/sslCertificates/existing-cert"
    error_message = "HTTPS proxy must attach existing_certificate_id."
  }

  assert {
    condition     = length(google_compute_security_policy.portal) == 0
    error_message = "Disabling enable_cloud_armor must omit the security policy."
  }

  assert {
    condition     = length(google_compute_address.nat) == 1
    error_message = "nat_ip_count = 1 must allocate exactly 1 static NAT IP."
  }

  assert {
    condition     = google_cloud_run_v2_service.portal.template[0].scaling[0].min_instance_count == 1
    error_message = "portal_desired_count = 1 must set Cloud Run min_instance_count to 1."
  }

  assert {
    condition     = google_compute_region_instance_group_manager.services["worker"].target_size == 0 && google_compute_region_instance_group_manager.services["notifyloop"].target_size == 0 && google_compute_region_instance_group_manager.services["bot"].target_size == 0
    error_message = "Standby without enable_bot_in_standby must set worker, notifyloop, and bot target_size to 0."
  }

  assert {
    condition     = length(google_monitoring_notification_channel.email) == 1
    error_message = "Setting alert_email_address must create an email notification channel."
  }
}

run "standby_with_bot_override" {
  command = plan

  variables {
    dns_management        = "external"
    standby               = true
    enable_bot            = true
    enable_bot_in_standby = true
  }

  assert {
    condition     = google_compute_region_instance_group_manager.services["worker"].target_size == 0 && google_compute_region_instance_group_manager.services["notifyloop"].target_size == 0
    error_message = "Standby must keep worker and notifyloop stopped even when enable_bot_in_standby is true."
  }

  assert {
    condition     = google_compute_region_instance_group_manager.services["bot"].target_size == 1
    error_message = "Standby with enable_bot and enable_bot_in_standby must run 1 bot instance."
  }

  assert {
    condition     = contains(keys(google_secret_manager_secret_iam_member.application), "bot/ISUXPORTAL_DISCORD_BOT_TOKEN")
    error_message = "Bot SA must receive ISUXPORTAL_DISCORD_BOT_TOKEN when enable_bot is true."
  }
}

run "normal_mode_with_bot_and_redis_tls" {
  command = apply

  variables {
    dns_management                = "external"
    standby                       = false
    enable_bot                    = true
    redis_transit_encryption_mode = "SERVER_AUTHENTICATION"
    redis_database                = 2
  }

  assert {
    condition     = google_compute_region_instance_group_manager.services["worker"].target_size == 1 && google_compute_region_instance_group_manager.services["notifyloop"].target_size == 1 && google_compute_region_instance_group_manager.services["bot"].target_size == 1
    error_message = "Normal mode with enable_bot must set target_size to 1 for worker, notifyloop, and bot."
  }

  assert {
    condition     = jsondecode(google_storage_bucket_object.infra_json.content).environment.REDIS_URL == "rediss://10.26.16.10:6379/2"
    error_message = "REDIS_URL must switch to rediss:// when redis_transit_encryption_mode is SERVER_AUTHENTICATION."
  }
}
