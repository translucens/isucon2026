mock_provider "google" {}
mock_provider "google-beta" {}
mock_provider "random" {}

variables {
  project_id          = "isucon-portal-test"
  name                = "portal-test"
  region              = "asia-northeast1"
  domain_name         = "portal.example.com"
  dns_management      = "cloud_dns"
  cloud_dns_zone_name = "portal-zone"
  github_repository   = "isucon/isucon2026"
  github_environment  = "portal-develop"
}

run "reject_plaintext_password_in_environment" {
  command = plan

  variables {
    environment = {
      ISUXPORTAL_ADMIN_PASSWORD = "plaintext-not-allowed"
    }
  }

  expect_failures = [var.environment]
}

run "reject_plaintext_webhook_in_environment" {
  command = plan

  variables {
    environment = {
      ISUXPORTAL_SLACK_WEBHOOK_URL = "https://hooks.example.invalid/webhook"
    }
  }

  expect_failures = [var.environment]
}

run "reject_discord_invite_in_environment" {
  command = plan

  variables {
    environment = {
      ISUXPORTAL_DISCORD_INVITE_URL = "https://discord.invalid/invite"
    }
  }

  expect_failures = [var.environment]
}

run "reject_missing_required_secrets" {
  command = plan

  variables {
    secret_keys = ["ISUXPORTAL_SESSION_SECRET"]
  }

  expect_failures = [var.secret_keys]
}

run "reject_enable_bot_without_bot_token_secret" {
  command = plan

  variables {
    enable_bot = true
  }

  expect_failures = [var.secret_keys]
}

run "reject_cloud_dns_without_zone_name" {
  command = plan

  variables {
    dns_management      = "cloud_dns"
    cloud_dns_zone_name = ""
  }

  expect_failures = [var.cloud_dns_zone_name]
}

run "reject_duplicate_availability_zones" {
  command = plan

  variables {
    availability_zones = ["asia-northeast1-a", "asia-northeast1-a"]
  }

  expect_failures = [var.availability_zones]
}

run "reject_invalid_nat_ip_count" {
  command = plan

  variables {
    nat_ip_count = 3
  }

  expect_failures = [var.nat_ip_count]
}

run "reject_invalid_portal_desired_count" {
  command = plan

  variables {
    portal_desired_count = 0
  }

  expect_failures = [var.portal_desired_count]
}

run "reject_invalid_redis_database" {
  command = plan

  variables {
    redis_database = 16
  }

  expect_failures = [var.redis_database]
}

run "reject_global_ssl_certificate_id" {
  command = plan

  variables {
    existing_certificate_id = "projects/isucon-portal-test/global/sslCertificates/global-cert"
  }

  expect_failures = [var.existing_certificate_id]
}

run "reject_wrong_region_certificate_id" {
  command = plan

  variables {
    existing_certificate_id = "projects/isucon-portal-test/locations/us-central1/certificates/other-region"
  }

  expect_failures = [var.existing_certificate_id]
}

run "reject_too_small_proxy_only_subnet_cidr" {
  command = plan

  variables {
    proxy_only_subnet_cidr = "10.26.32.0/28"
  }

  expect_failures = [var.proxy_only_subnet_cidr]
}
