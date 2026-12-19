mock_provider "google" {
  mock_resource "google_compute_address" {
    defaults = {
      address = "34.84.40.50"
    }
  }

  mock_resource "google_compute_instance" {
    defaults = {
      instance_id = "4234567890123456789"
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
      private_key_pem = "MOCK-PRIVATE-KEY"
    }
  }

  mock_resource "tls_self_signed_cert" {
    defaults = {
      cert_pem = "MOCK-CERT-PEM"
    }
  }
}

run "router_userdata_and_portal_envcheck_lockdown" {
  command = apply

  variables {
    project_id    = "isucon2026-test"
    team_count    = 2
    service_image = "projects/isucon2026-test/global/images/isucon2026-problem-server-v1"
    router_image  = "projects/isucon2026-test/global/images/isucon2026-router-v1"
    portal_team_ids = {
      "2" = 2001
    }
    team_admin_ssh_public_keys = {
      "2" = ["ssh-ed25519 BBBB admin-key"]
    }
    team_ssh_public_keys = {
      "2" = ["ssh-ed25519 AAAA participant-key"]
    }
  }

  # Router cloud-init writes network config, systemd unit, script, env files, and combined HAProxy PEM
  assert {
    condition     = startswith(google_compute_instance.router["1"].metadata["user-data"], "#cloud-config\n")
    error_message = "Router user-data must be a cloud-config YAML document."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["1"].metadata["user-data"], "/etc/cloud/cloud.cfg.d/99-isucon-router-network.cfg") && strcontains(google_compute_instance.router["1"].metadata["user-data"], "/var/lib/cloud/scripts/per-boot/isucon-router-data0") && strcontains(google_compute_instance.router["1"].metadata["user-data"], "/etc/systemd/system/isucon-router-data-link.service")
    error_message = "Router user-data must install cloud-init disablement, per-boot reconfigure, and data-link systemd unit."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["1"].metadata["user-data"], base64encode("MOCK-CERT-PEM\nMOCK-PRIVATE-KEY\n"))
    error_message = "Router user-data must combine TLS cert and private key into a single HAProxy PEM."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["1"].metadata["user-data"], "until /usr/local/sbin/isucon-router-network --address 192.168.10.10/24 --gateway 192.168.10.1 --mtu 8896 --route 192.168.1.0/24 --route 192.168.2.0/24 --route 192.168.3.0/24 --route 192.168.4.0/24 --route 35.191.0.0/16 --route 130.211.0.0/22; do sleep 5; done")
    error_message = "Router runcmd must configure data0 with MTU 8896, all 4 team server routes, and GCP health check routes before starting services."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["1"].metadata["user-data"], "isucon-data-proxy-block.service") && strcontains(google_compute_instance.router["1"].metadata["user-data"], "ip daddr { 192.168.10.10, 192.168.10.20 } tcp dport { 8080, 443, 18081 } counter drop")
    error_message = "Router user-data must install and enable isucon-data-proxy-block.service."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["1"].metadata["user-data"], "isucon-router-ilb-vip.service") && strcontains(google_compute_instance.router["1"].metadata["user-data"], "ip route replace local 192.168.10.20/32 dev lo")
    error_message = "Router user-data must configure local route for the ILB VIP on lo."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["1"].metadata["user-data"], "systemctl enable --now isureal-router-control isureal-router isureal-haproxy")
    error_message = "Router runcmd must start isureal-router-control, isureal-router, and isureal-haproxy."
  }

  # Team 1 (no portal_team_ids): no envcheck.json or portal labels, but Router SSH lockdown is unconditional
  assert {
    condition     = google_compute_instance.server["team1-app1"].labels["role"] == "problem-server" && !contains(keys(google_compute_instance.server["team1-app1"].labels), "isucon_team_id")
    error_message = "Team without portal_team_ids must use role=problem-server and omit isucon_team_id."
  }

  assert {
    condition     = !strcontains(google_compute_instance.router["1"].metadata["user-data"], "/etc/isucon/envcheck.json") && !contains(keys(google_compute_instance.router["1"].metadata), "isucon-benchmark-host")
    error_message = "Team without portal_team_ids must omit envcheck.json and isucon-benchmark-host."
  }

  assert {
    condition     = google_compute_instance.router["1"].metadata["enable-oslogin"] == "FALSE" && google_compute_instance.router["1"].metadata["block-project-ssh-keys"] == "true" && strcontains(google_compute_instance.router["1"].metadata["user-data"], "bootcmd:") && strcontains(google_compute_instance.router["1"].metadata["user-data"], "/etc/default/instance_configs.cfg") && strcontains(google_compute_instance.router["1"].metadata["user-data"], "/etc/ssh/sshd_config.d/99-isucon-router-lockdown.conf")
    error_message = "Router SSH lockdown metadata and bootcmd must be enabled unconditionally for all teams."
  }

  # Team 2 (with portal_team_ids): labels, metadata, envcheck.json, and Router SSH lockdown
  assert {
    condition     = google_compute_instance.server["team2-app1"].labels["role"] == "contestant" && google_compute_instance.server["team2-app1"].labels["isucon_team_id"] == "2001" && google_compute_instance.server["team2-app1"].labels["isucon_instance_num"] == "1"
    error_message = "team2-app1 must set contestant labels and isucon_instance_num=1."
  }

  assert {
    condition     = google_compute_instance.server["team2-db1"].labels["isucon_instance_num"] == "4"
    error_message = "team2-db1 must set isucon_instance_num=4."
  }

  assert {
    condition     = google_compute_instance.router["2"].labels["role"] == "router" && google_compute_instance.router["2"].labels["isucon_team_id"] == "2001" && google_compute_instance.router["2"].labels["isucon_instance_num"] == "5"
    error_message = "team2-router must set role=router, isucon_team_id=2001, isucon_instance_num=5."
  }

  assert {
    condition     = google_compute_instance.router["2"].metadata["isucon-benchmark-host"] == "app.team2-gcp.127.0.0.1.nip.io" && google_compute_instance.router["2"].metadata["enable-oslogin"] == "FALSE" && google_compute_instance.router["2"].metadata["block-project-ssh-keys"] == "true"
    error_message = "team2-router metadata must set isucon-benchmark-host and disable OS Login / project SSH keys."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["2"].metadata["user-data"], "/etc/isucon/envcheck.json") && strcontains(google_compute_instance.router["2"].metadata["user-data"], "/etc/default/instance_configs.cfg") && strcontains(google_compute_instance.router["2"].metadata["user-data"], "/etc/ssh/sshd_config.d/99-isucon-router-lockdown.conf")
    error_message = "team2-router user-data must write envcheck.json, guest-agent lockdown, and sshd lockdown configs."
  }

  assert {
    condition     = strcontains(google_compute_instance.router["2"].metadata["user-data"], "isuadmin") && !strcontains(google_compute_instance.router["2"].metadata["user-data"], "/home/isucon/.ssh") && !strcontains(google_compute_instance.router["2"].metadata["user-data"], "ec2-instance-connect")
    error_message = "team2-router must configure isuadmin only, never participant keys or AWS ec2-instance-connect."
  }

  assert {
    condition = strcontains(
      google_compute_instance.server["team2-app1"].metadata["user-data"],
      base64encode(jsonencode({
        router_image  = "projects/isucon2026-test/global/images/isucon2026-router-v1"
        service_image = "projects/isucon2026-test/global/images/isucon2026-problem-server-v1"
        types         = ["n1-custom-2-4096", "c4-highcpu-2", "c4-highcpu-2", "n1-custom-2-4096", "c4-highcpu-4"]
      }))
    )
    error_message = "team2 server user-data must embed base64 envcheck.json with expected images and 5 machine types."
  }
}
