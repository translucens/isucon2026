mock_provider "google" {
  mock_resource "google_compute_address" {
    defaults = {
      address = "34.84.50.60"
    }
  }

  mock_resource "google_compute_instance" {
    defaults = {
      instance_id = "5234567890123456789"
    }
  }

  mock_resource "google_service_account" {
    defaults = {
      email = "isucon2026-instance@isucon2026-test.iam.gserviceaccount.com"
    }
  }
}

mock_provider "tls" {}

run "external_tls_and_direct_ssh_and_pd_ssd" {
  command = apply

  variables {
    project_id                     = "isucon2026-test"
    team_count                     = 1
    service_image                  = "projects/isucon2026-test/global/images/isucon2026-problem-server-v1"
    router_image                   = "projects/isucon2026-test/global/images/isucon2026-router-v1"
    tls_certificate                = "EXTERNAL-CERT"
    tls_private_key                = "EXTERNAL-KEY"
    disk_type                      = "pd-ssd"
    ssh_cidrs                      = ["198.51.100.5/32"]
    enable_instance_compute_viewer = true
  }

  assert {
    condition     = length(google_project_iam_member.instance_compute_viewer) == 1 && google_project_iam_member.instance_compute_viewer[0].role == "roles/compute.viewer"
    error_message = "enable_instance_compute_viewer = true must grant roles/compute.viewer."
  }

  assert {
    condition     = length(tls_private_key.router_shared) == 0 && length(tls_self_signed_cert.router_shared) == 0 && length(tls_private_key.router_independent) == 0
    error_message = "External TLS must suppress self-signed certificate generation."
  }

  assert {
    condition     = strcontains(nonsensitive(google_compute_instance.router["1"].metadata["user-data"]), base64encode("EXTERNAL-CERT\nEXTERNAL-KEY\n"))
    error_message = "External TLS certificate and key must be written into Router HAProxy PEM."
  }

  assert {
    condition     = length(google_compute_firewall.server_direct_ssh) == 1 && contains(google_compute_firewall.server_direct_ssh[0].source_ranges, "198.51.100.5/32")
    error_message = "ssh_cidrs must create the server_direct_ssh firewall rule."
  }

  assert {
    condition     = google_compute_instance.server["team1-db1"].boot_disk[0].initialize_params[0].type == "pd-ssd"
    error_message = "disk_type override must apply to boot disks."
  }
}

run "rejects_invalid_team_count" {
  command = plan

  variables {
    project_id    = "isucon2026-test"
    team_count    = 16
    service_image = "projects/isucon2026-test/global/images/isucon2026-problem-server-v1"
    router_image  = "projects/isucon2026-test/global/images/isucon2026-router-v1"
  }

  expect_failures = [
    var.team_count,
  ]
}

run "rejects_invalid_server_key" {
  command = plan

  variables {
    project_id    = "isucon2026-test"
    team_count    = 1
    service_image = "projects/isucon2026-test/global/images/isucon2026-problem-server-v1"
    router_image  = "projects/isucon2026-test/global/images/isucon2026-router-v1"
    team_server_machine_types = {
      "1" = {
        app4 = "c4-highcpu-4"
      }
    }
  }

  expect_failures = [
    var.team_server_machine_types,
  ]
}

run "rejects_wildcard_ssh_cidr" {
  command = plan

  variables {
    project_id    = "isucon2026-test"
    team_count    = 1
    service_image = "projects/isucon2026-test/global/images/isucon2026-problem-server-v1"
    router_image  = "projects/isucon2026-test/global/images/isucon2026-router-v1"
    ssh_cidrs     = ["0.0.0.0/0"]
  }

  expect_failures = [
    var.ssh_cidrs,
  ]
}
