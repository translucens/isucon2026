mock_provider "google" {
  mock_resource "google_compute_address" {
    defaults = {
      address = "34.84.30.40"
    }
  }

  mock_resource "google_compute_instance" {
    defaults = {
      instance_id = "3234567890123456789"
    }
  }

  mock_resource "google_service_account" {
    defaults = {
      email = "isucon2026-instance@isucon2026-test.iam.gserviceaccount.com"
    }
  }
}

mock_provider "tls" {
  mock_resource "tls_private_key" {
    defaults = {
      private_key_pem = "-----BEGIN EC PRIVATE KEY-----\nMOCKKEY\n-----END EC PRIVATE KEY-----"
    }
  }

  mock_resource "tls_self_signed_cert" {
    defaults = {
      cert_pem = "-----BEGIN CERTIFICATE-----\nMOCKCERT\n-----END CERTIFICATE-----"
    }
  }
}

run "per_team_images_machine_types_tls_protection_and_power" {
  command = apply

  variables {
    project_id               = "isucon2026-test"
    team_count               = 7
    disabled_instance_teams  = [1, 2, 3]
    stopped_teams            = [6]
    independent_tls_teams    = [7]
    protected_database_teams = [7]
    guard_teams              = [6, 7]
    guard_stopped_teams      = [6]
    early_jpeg_teams         = [7]
    portal_team_ids = {
      "7" = 700
    }
    team_ssh_public_keys = {
      "7" = ["ssh-ed25519 AAAA fixture"]
    }
    team_admin_ssh_public_keys = {
      "7" = ["ssh-ed25519 BBBB adminfixture"]
    }
    service_image = "projects/isucon2026-test/global/images/img-service"
    router_image  = "projects/isucon2026-test/global/images/img-router"
    team_images = {
      "7" = {
        service_image = "projects/isucon2026-test/global/images/img-new-service"
        router_image  = "projects/isucon2026-test/global/images/img-new-router"
      }
    }
    team_router_machine_types = {
      "7" = "c4-highcpu-8"
    }
    team_server_machine_types = {
      "7" = {
        app2 = "c4-highcpu-4"
      }
    }
  }

  # 4 active teams (4..7) => 4 Routers + 16 Servers
  assert {
    condition     = length(google_compute_instance.router) == 4 && length(google_compute_instance.server) == 16
    error_message = "Expected 4 Routers and 16 servers for teams 4..7."
  }

  # Per-team image pinning
  assert {
    condition     = google_compute_instance.router["7"].boot_disk[0].initialize_params[0].image == "projects/isucon2026-test/global/images/img-new-router"
    error_message = "team7 Router must use overridden router_image."
  }

  assert {
    condition     = google_compute_instance.router["6"].boot_disk[0].initialize_params[0].image == "projects/isucon2026-test/global/images/img-router"
    error_message = "team6 Router must keep default router_image."
  }

  assert {
    condition     = google_compute_instance.server["team7-app1"].boot_disk[0].initialize_params[0].image == "projects/isucon2026-test/global/images/img-new-service"
    error_message = "team7 servers must use overridden service_image."
  }

  assert {
    condition     = google_compute_instance.server["team6-app1"].boot_disk[0].initialize_params[0].image == "projects/isucon2026-test/global/images/img-service"
    error_message = "team6 servers must keep default service_image."
  }

  # Per-team machine type overrides
  assert {
    condition     = google_compute_instance.router["7"].machine_type == "c4-highcpu-8" && google_compute_instance.router["6"].machine_type == "c4-highcpu-4"
    error_message = "team7 Router must use c4-highcpu-8 while team6 Router stays c4-highcpu-4."
  }

  assert {
    condition     = google_compute_instance.server["team7-app2"].machine_type == "c4-highcpu-4" && google_compute_instance.server["team7-app1"].machine_type == "n1-custom-2-4096" && google_compute_instance.server["team6-app2"].machine_type == "c4-highcpu-2"
    error_message = "Only team7-app2 should override machine_type to c4-highcpu-4."
  }

  # Stopped teams use desired_status = "TERMINATED"
  assert {
    condition     = google_compute_instance.router["6"].desired_status == "TERMINATED" && google_compute_instance.server["team6-db1"].desired_status == "TERMINATED"
    error_message = "Stopped team 6 instances must set desired_status = TERMINATED."
  }

  assert {
    condition     = google_compute_instance.router["7"].desired_status == "RUNNING" && google_compute_instance.server["team7-db1"].desired_status == "RUNNING"
    error_message = "Running team 7 instances must set desired_status = RUNNING."
  }

  # Database deletion protection
  assert {
    condition     = google_compute_instance.server["team7-db1"].deletion_protection == true
    error_message = "protected_database_teams must enable deletion_protection on team7-db1."
  }

  assert {
    condition     = google_compute_instance.server["team7-app1"].deletion_protection == false && google_compute_instance.server["team6-db1"].deletion_protection == false
    error_message = "Non-DB servers and unprotected teams must keep deletion_protection = false."
  }

  # Independent TLS certificate for team 7 without polluting shared cert SANs
  assert {
    condition     = length(tls_self_signed_cert.router_shared[0].dns_names) == 12 && !contains(tls_self_signed_cert.router_shared[0].dns_names, "team7-gcp.127.0.0.1.nip.io")
    error_message = "Shared TLS cert must cover teams 1..6 only (12 SANs)."
  }

  assert {
    condition     = toset(tls_self_signed_cert.router_independent["7"].dns_names) == toset(["team7-gcp.127.0.0.1.nip.io", "*.team7-gcp.127.0.0.1.nip.io"])
    error_message = "Independent TLS cert for team 7 must contain team7 domain and wildcard."
  }

  # Guard & early JPEG flags in service user-data
  assert {
    condition     = strcontains(google_compute_instance.server["team7-app1"].metadata["user-data"], "systemctl enable --now isureal-guard")
    error_message = "team7 app servers must enable isureal-guard."
  }

  assert {
    condition     = !strcontains(google_compute_instance.server["team6-app1"].metadata["user-data"], "systemctl enable --now isureal-guard") && strcontains(google_compute_instance.server["team6-app1"].metadata["user-data"], "systemctl disable --now isureal-guard.service")
    error_message = "guard_stopped_teams must override guard_teams on team6 app servers."
  }

  assert {
    condition     = !strcontains(google_compute_instance.server["team7-db1"].metadata["user-data"], "isureal-guard") && strcontains(google_compute_instance.server["team7-db1"].metadata["user-data"], "systemctl enable --now postgresql")
    error_message = "db1 must start postgresql and never enable guard."
  }

  assert {
    condition     = strcontains(google_compute_instance.server["team7-app1"].metadata["user-data"], base64encode(file("${path.module}/templates/early-jpeg.sh")))
    error_message = "early_jpeg_teams must embed early-jpeg.sh on team7 app servers."
  }

  assert {
    condition     = !strcontains(google_compute_instance.server["team6-app1"].metadata["user-data"], "team9-early-jpeg-v2")
    error_message = "Non-early-jpeg teams must not embed early-jpeg.sh."
  }

  # SSH keys on team7 vs team6
  assert {
    condition     = strcontains(google_compute_instance.server["team7-app1"].metadata["user-data"], base64encode("ssh-ed25519 AAAA fixture\n")) && strcontains(google_compute_instance.server["team7-app1"].metadata["user-data"], base64encode("ssh-ed25519 BBBB adminfixture\n"))
    error_message = "team7 servers must install both isucon and isuadmin SSH public keys."
  }

  assert {
    condition     = !strcontains(google_compute_instance.server["team6-app1"].metadata["user-data"], "authorized_keys")
    error_message = "Teams without configured SSH keys must not touch authorized_keys."
  }
}
