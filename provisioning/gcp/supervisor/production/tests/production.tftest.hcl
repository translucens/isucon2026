mock_provider "google" {}

variables {
  project_id      = "isucon2026-production"
  region          = "asia-northeast1"
  zones           = ["asia-northeast1-a", "asia-northeast1-b", "asia-northeast1-c"]
  portal_endpoint = "https://portal.isucon.net"
  image           = "asia-northeast1-docker.pkg.dev/isucon2026-production/isucon2026-production-supervisor@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  token_secret_id = "ISUXPORTAL_BENCH_TOKEN"
  desired_count   = 3
}

run "production_pool_in_portal_vpc_with_public_ips" {
  command = plan

  variables {
    portal_network = "projects/isucon2026-production/global/networks/isuxportal-production-vpc"
  }

  assert {
    condition     = length(google_compute_network.production) == 0
    error_message = "Production pool must reuse portal_network when provided."
  }

  assert {
    condition     = google_compute_subnetwork.pool.network == "projects/isucon2026-production/global/networks/isuxportal-production-vpc"
    error_message = "Pool subnetwork must attach to portal_network."
  }

  assert {
    condition     = length(google_compute_router_nat.production) == 0
    error_message = "Direct public IP mode must not create a Cloud NAT."
  }

  assert {
    condition     = google_artifact_registry_repository.images[0].docker_config[0].immutable_tags == true
    error_message = "Production Artifact Registry repository must enforce immutable tags."
  }

  assert {
    condition     = module.supervisor_pool.instance_group_manager_name == "isucon2026-production-supervisor"
    error_message = "Production MIG name must match var.name."
  }

  assert {
    condition     = strcontains(module.supervisor_pool.cloud_init_rendered, "Router registration required") && strcontains(module.supervisor_pool.cloud_init_rendered, "--scale large --timeout 300s")
    error_message = "Production worker must require Router registration and pass --scale large --timeout 300s."
  }

  assert {
    condition     = strcontains(module.supervisor_pool.cloud_init_rendered, "ISUXPORTAL_SUPERVISOR_ENDPOINT_URL=https://portal.isucon.net") && strcontains(module.supervisor_pool.cloud_init_rendered, "ISUXPORTAL_SUPERVISOR_HARD_TIMEOUT=310") && strcontains(module.supervisor_pool.cloud_init_rendered, "ISUXBENCH_IMAGES=/opt/isucon/photos/merged.zip") && strcontains(module.supervisor_pool.cloud_init_rendered, "ISUXBENCH_IMAGE_DIGESTS=/opt/isucon/photos/image-digests-large.bin")
    error_message = "Production worker cloud-init must set production endpoint, hard timeout 310, photo archive, and image digests."
  }

  assert {
    condition     = google_compute_subnetwork.pool.ip_cidr_range == "10.27.48.0/20"
    error_message = "Default production pool subnet_cidr must be 10.27.48.0/20 to avoid colliding with Portal Regional LB proxy-only subnet (x.y.32.0/23)."
  }

  assert {
    condition     = !strcontains(module.supervisor_pool.cloud_init_rendered, "ISUXPORTAL_SUPERVISOR_TEAM_ID")
    error_message = "Production pool must poll all teams (no TEAM_ID restriction)."
  }

  assert {
    condition     = strcontains(module.supervisor_pool.cloud_init_rendered, "ExecStart=/bin/bash /var/lib/supervisor/run-supervisor.sh") && strcontains(module.supervisor_pool.cloud_init_rendered, "export DOCKER_CONFIG=/run/supervisor-docker")
    error_message = "Production worker cloud-init must handle COS /var noexec and read-only /root."
  }
}

run "rejects_fewer_than_three_zones" {
  command = plan

  variables {
    zones = ["asia-northeast1-a", "asia-northeast1-b"]
  }

  expect_failures = [
    var.zones,
  ]
}

run "rejects_zero_desired_count" {
  command = plan

  variables {
    desired_count = 0
  }

  expect_failures = [
    var.desired_count,
  ]
}
