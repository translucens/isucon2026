mock_provider "google" {}
mock_provider "random" {}

variables {
  project_id  = "isucon2026-bench-dev"
  region      = "asia-northeast1"
  environment = "dev"
}

run "dedicated_network_defaults" {
  command = plan

  assert {
    condition     = google_artifact_registry_repository.images.format == "DOCKER"
    error_message = "Artifact Registry repository must use DOCKER format."
  }

  assert {
    condition     = google_artifact_registry_repository.images.docker_config[0].immutable_tags == true
    error_message = "Artifact Registry repository must enforce immutable tags."
  }

  assert {
    condition     = google_storage_bucket.results.uniform_bucket_level_access == true
    error_message = "Results GCS bucket must enforce uniform bucket-level access."
  }

  assert {
    condition     = google_storage_bucket.results.public_access_prevention == "enforced"
    error_message = "Results GCS bucket must enforce public access prevention."
  }

  assert {
    condition     = length(google_storage_bucket.results.lifecycle_rule) == 1 && contains(one(google_storage_bucket.results.lifecycle_rule[0].condition).matches_prefix, "runs/") && contains(one(google_storage_bucket.results.lifecycle_rule[0].condition).matches_prefix, "host-stats/")
    error_message = "Results GCS bucket must expire runs/ and host-stats/ prefixes while keeping assets/."
  }

  assert {
    condition     = length(google_compute_network.bench) == 1 && length(google_compute_router_nat.bench) == 1 && length(google_compute_address.egress) == 1
    error_message = "Dedicated network mode must create VPC, Cloud NAT, and static egress IP."
  }

  assert {
    condition     = length(google_compute_firewall.router_ingress) == 0
    error_message = "Router firewall rule should not be created when router_public_network is null."
  }

  assert {
    condition     = google_cloud_run_v2_job.bench.template[0].template[0].execution_environment == "EXECUTION_ENVIRONMENT_GEN2"
    error_message = "Cloud Run v2 Job must use GEN2 execution environment for GCS volume mounts and cgroup v2 stats."
  }

  assert {
    condition     = google_cloud_run_v2_job.bench.template[0].template[0].vpc_access[0].egress == "ALL_TRAFFIC"
    error_message = "Cloud Run v2 Job must route ALL_TRAFFIC via Direct VPC Egress to preserve static NAT IP."
  }

  assert {
    condition     = google_cloud_run_v2_job.bench.template[0].template[0].containers[0].resources[0].limits["cpu"] == "4" && google_cloud_run_v2_job.bench.template[0].template[0].containers[0].resources[0].limits["memory"] == "8Gi"
    error_message = "Cloud Run v2 Job must default to 4 vCPU and 8Gi memory."
  }

  assert {
    condition     = google_storage_bucket_iam_member.results_object_user.role == "roles/storage.objectUser"
    error_message = "Runner SA must have roles/storage.objectUser on the results bucket for writable GCS FUSE mounts."
  }

  assert {
    condition     = contains(keys(google_project_service.apis), "iam.googleapis.com")
    error_message = "Bench-runner must enable iam.googleapis.com for runner service account creation."
  }

  assert {
    condition     = strcontains(google_cloud_run_v2_job.bench.template[0].template[0].containers[0].args[0], "cp -r /results/. \"/gcs/runs/$${RUN_ID}/\" || exit 1")
    error_message = "Bench-runner entrypoint must copy results to GCS FUSE with cp -r and fail on error."
  }

  assert {
    condition     = google_project_iam_member.logging_writer.role == "roles/logging.logWriter"
    error_message = "Runner SA must have roles/logging.logWriter."
  }
}

run "shared_network_and_router_firewall" {
  command = plan

  variables {
    shared_network = {
      network           = "projects/isucon2026-bench-dev/global/networks/portal-vpc"
      subnetwork        = "projects/isucon2026-bench-dev/regions/asia-northeast1/subnetworks/portal-subnet"
      egress_public_ips = ["34.84.10.20", "34.84.10.21"]
    }
    router_public_network = "projects/isucon2026-bench-dev/global/networks/contest-public-vpc"
  }

  assert {
    condition     = length(google_compute_network.bench) == 0 && length(google_compute_router_nat.bench) == 0 && length(google_compute_address.egress) == 0
    error_message = "Shared network mode must not create a dedicated VPC, Cloud NAT, or static egress IP."
  }

  assert {
    condition     = google_cloud_run_v2_job.bench.template[0].template[0].vpc_access[0].network_interfaces[0].subnetwork == "projects/isucon2026-bench-dev/regions/asia-northeast1/subnetworks/portal-subnet"
    error_message = "Cloud Run v2 Job must attach to the shared subnetwork."
  }

  assert {
    condition     = length(google_compute_firewall.router_ingress) == 1
    error_message = "Router firewall rule must be created when router_public_network is configured."
  }

  assert {
    condition     = toset(google_compute_firewall.router_ingress[0].source_ranges) == toset(["34.84.10.20/32", "34.84.10.21/32"])
    error_message = "Router firewall rule must allow the shared NAT egress /32 addresses."
  }

  assert {
    condition     = toset(google_compute_firewall.router_ingress[0].target_tags) == toset(["isucon2026-router-public", "isucon-router"])
    error_message = "Default router_target_tags must match contest Router VM tags."
  }

  assert {
    condition     = one(google_compute_firewall.router_ingress[0].allow).protocol == "tcp" && toset(one(google_compute_firewall.router_ingress[0].allow).ports) == toset(["8080"])
    error_message = "Router firewall rule must allow TCP port 8080."
  }
}

run "rejects_invalid_scale" {
  command = plan

  variables {
    default_scale = "medium"
  }

  expect_failures = [
    var.default_scale,
  ]
}

run "rejects_invalid_shared_network_ip" {
  command = plan

  variables {
    shared_network = {
      network           = "portal-vpc"
      subnetwork        = "portal-subnet"
      egress_public_ips = ["not-an-ip"]
    }
  }

  expect_failures = [
    var.shared_network,
  ]
}
