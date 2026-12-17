mock_provider "google" {}

variables {
  project_id      = "isucon2026-supervisor-dev"
  region          = "asia-northeast1"
  zones           = ["asia-northeast1-a"]
  environment     = "portal-dev"
  image           = "asia-northeast1-docker.pkg.dev/isucon2026-supervisor-dev/isucon2026-supervisor-portal-dev@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  portal_endpoint = "https://portal-dev.isucon.net"
  token_secret_id = "ISUXPORTAL_BENCH_TOKEN"
  instance_name   = "asia-northeast1-a"
}

run "dedicated_nat_and_target_overrides" {
  command = plan

  variables {
    router_public_network = "projects/isucon2026-supervisor-dev/global/networks/contest-public-vpc"
    benchmark_scale       = "large"
    benchmark_images      = "/opt/isucon/photos/merged.zip"
    target_overrides = {
      "34.84.1.10" = {
        target = "34.84.2.20"
        host   = "app.team1-gcp.127.0.0.1.nip.io"
      }
    }
  }

  assert {
    condition     = google_artifact_registry_repository.images.docker_config[0].immutable_tags == true
    error_message = "Supervisor Artifact Registry repository must enforce immutable tags."
  }

  assert {
    condition     = length(google_compute_network.supervisor) == 1 && length(google_compute_router_nat.supervisor) == 1 && length(google_compute_address.egress) == 1
    error_message = "Dedicated NAT mode must provision VPC, Cloud Router, Cloud NAT, and static egress IP."
  }

  assert {
    condition     = google_secret_manager_secret_iam_member.token_accessor.role == "roles/secretmanager.secretAccessor" && google_secret_manager_secret_iam_member.token_accessor.secret_id == "ISUXPORTAL_BENCH_TOKEN"
    error_message = "Worker SA must only be granted roles/secretmanager.secretAccessor on the configured secret ID."
  }

  assert {
    condition     = module.supervisor_pool["shared"].instance_group_manager_name == "isucon2026-supervisor-portal-dev"
    error_message = "Shared pool MIG name should match full stack name."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "--ulimit nofile=100000:100000") && strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "--ulimit nproc=100000:100000")
    error_message = "COS cloud-init must configure nofile=100000 and nproc=100000 ulimits."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "ISUXBENCH_IMAGES=/opt/isucon/photos/merged.zip")
    error_message = "COS cloud-init must pass ISUXBENCH_IMAGES when benchmark_images is configured."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "'34.84.1.10') exec /usr/local/bin/isureal-bench \"$@\" --target '34.84.2.20' --host 'app.team1-gcp.127.0.0.1.nip.io' --target-port 8080 --scale large ;;")
    error_message = "COS cloud-init must render target_overrides proxy script."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "secretmanager.googleapis.com/v1/projects/") && strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "ISUXPORTAL_BENCH_TOKEN")
    error_message = "COS cloud-init must fetch token from Secret Manager at boot via secret ID reference."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "ExecStart=/bin/bash /var/lib/supervisor/run-supervisor.sh")
    error_message = "COS systemd unit must invoke /var/lib/supervisor/run-supervisor.sh via /bin/bash because COS mounts /var noexec."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "export DOCKER_CONFIG=/run/supervisor-docker") && strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "rm -rf \"$DOCKER_CONFIG\"")
    error_message = "COS cloud-init must set DOCKER_CONFIG under /run and clean it up after docker pull so docker login never touches read-only /root."
  }

  assert {
    condition     = toset(google_compute_firewall.router_ingress[0].target_tags) == toset(["isucon2026-router-public", "isucon-router"])
    error_message = "Default router_target_tags must match contest Router VM tags."
  }
}

run "shared_network_and_per_team_overrides" {
  command = plan

  variables {
    team_ids = ["1", "2"]
    team_images = {
      "1" = "asia-northeast1-docker.pkg.dev/isucon2026-supervisor-dev/team1@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    }
    team_endpoints = {
      "2" = "https://alt-portal.example.com"
    }
    router_public_network = "projects/isucon2026-supervisor-dev/global/networks/contest-public-vpc"
    shared_network = {
      network           = "projects/isucon2026-supervisor-dev/global/networks/portal-vpc"
      subnetwork        = "projects/isucon2026-supervisor-dev/regions/asia-northeast1/subnetworks/portal-subnet"
      egress_public_ips = ["34.84.99.10"]
    }
  }

  assert {
    condition     = length(google_compute_network.supervisor) == 0 && length(google_compute_router_nat.supervisor) == 0
    error_message = "Shared network mode must not create dedicated VPC or Cloud NAT."
  }

  assert {
    condition     = length(module.supervisor_pool) == 2
    error_message = "Per-team mode must create one supervisor-pool MIG per team_id."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["team-1"].cloud_init_rendered, "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb") && strcontains(module.supervisor_pool["team-1"].cloud_init_rendered, "ISUXPORTAL_SUPERVISOR_TEAM_ID=1")
    error_message = "Team 1 worker must use team_images override and ISUXPORTAL_SUPERVISOR_TEAM_ID=1."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["team-2"].cloud_init_rendered, "ISUXPORTAL_SUPERVISOR_ENDPOINT_URL=https://alt-portal.example.com") && strcontains(module.supervisor_pool["team-2"].cloud_init_rendered, "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    error_message = "Team 2 worker must use team_endpoints override and default image."
  }

  assert {
    condition     = length(google_compute_firewall.router_ingress) == 1 && toset(google_compute_firewall.router_ingress[0].source_ranges) == toset(["34.84.99.10/32"])
    error_message = "Router firewall rule must allow the shared NAT egress /32."
  }
}

run "shared_pool_require_router_registration" {
  command = plan

  variables {
    zones                       = ["asia-northeast1-a", "asia-northeast1-b", "asia-northeast1-c"]
    desired_count               = 3
    instance_name               = ""
    assign_public_ip            = true
    benchmark_timeout           = "300s"
    hard_timeout                = 310
    benchmark_images            = "/opt/isucon/photos/merged.zip"
    benchmark_image_digests     = "/opt/isucon/photos/image-digests-large.bin"
    require_router_registration = true
  }

  assert {
    condition     = length(google_compute_router_nat.supervisor) == 0
    error_message = "Direct public IP workers should not allocate a Cloud NAT."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "Router registration required") && strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "--timeout 300s")
    error_message = "Shared pool must enforce Router registration and pass --timeout 300s."
  }

  assert {
    condition     = strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "ISUXBENCH_IMAGE_DIGESTS=/opt/isucon/photos/image-digests-large.bin") && strcontains(module.supervisor_pool["shared"].cloud_init_rendered, "ISUXPORTAL_SUPERVISOR_HARD_TIMEOUT=310")
    error_message = "Shared pool must pass ISUXBENCH_IMAGE_DIGESTS and HARD_TIMEOUT=310."
  }
}

run "rejects_unpinned_image" {
  command = plan

  variables {
    image = "asia-northeast1-docker.pkg.dev/proj/repo:latest"
  }

  expect_failures = [
    var.image,
  ]
}

run "rejects_http_portal_endpoint" {
  command = plan

  variables {
    portal_endpoint = "http://portal-dev.isucon.net"
  }

  expect_failures = [
    var.portal_endpoint,
  ]
}

run "rejects_invalid_benchmark_scale" {
  command = plan

  variables {
    benchmark_scale = "large; exit 0"
  }

  expect_failures = [
    var.benchmark_scale,
  ]
}

run "rejects_invalid_benchmark_images" {
  command = plan

  variables {
    benchmark_images = "http://assets.example/merged.zip"
  }

  expect_failures = [
    var.benchmark_images,
  ]
}
