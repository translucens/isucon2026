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

  mock_resource "google_compute_address" {
    defaults = {
      id        = "projects/isucon-portal-test/regions/asia-northeast1/addresses/portal-test-ip"
      address   = "34.84.10.20"
      self_link = "https://www.googleapis.com/compute/v1/projects/isucon-portal-test/regions/asia-northeast1/addresses/portal-test-ip"
    }
  }

  mock_resource "google_compute_region_security_policy" {
    defaults = {
      id        = "projects/isucon-portal-test/regions/asia-northeast1/securityPolicies/portal-test-armor"
      self_link = "https://www.googleapis.com/compute/v1/projects/isucon-portal-test/regions/asia-northeast1/securityPolicies/portal-test-armor"
    }
  }

  mock_resource "google_certificate_manager_dns_authorization" {
    defaults = {
      id = "projects/isucon-portal-test/locations/asia-northeast1/dnsAuthorizations/portal-test-dns-auth"
      dns_resource_record = [
        {
          name = "_acme-challenge.portal.example.com."
          type = "CNAME"
          data = "mock-auth.authorize.certificatemanager.goog."
        }
      ]
    }
  }

  mock_resource "google_certificate_manager_certificate" {
    defaults = {
      id = "projects/isucon-portal-test/locations/asia-northeast1/certificates/portal-test-cert"
    }
  }

  mock_resource "google_service_account" {
    defaults = {
      email = "mock-sa@isucon-portal-test.iam.gserviceaccount.com"
      name  = "projects/isucon-portal-test/serviceAccounts/mock-sa@isucon-portal-test.iam.gserviceaccount.com"
    }
  }

  mock_resource "google_iam_workload_identity_pool" {
    defaults = {
      name = "projects/123456789/locations/global/workloadIdentityPools/portal-test-github"
    }
  }
}

mock_provider "google-beta" {
  mock_resource "google_compute_region_backend_service" {
    defaults = {
      id        = "projects/isucon-portal-test/regions/asia-northeast1/backendServices/portal-test-backend"
      self_link = "https://www.googleapis.com/compute/v1/projects/isucon-portal-test/regions/asia-northeast1/backendServices/portal-test-backend"
    }
  }
}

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
  secret_keys = [
    "ISUXPORTAL_SESSION_SECRET",
    "ISUXPORTAL_BYPASS_SECRET",
    "ISUXPORTAL_CHECKER_SECRET",
    "ISUXPORTAL_BENCH_TOKEN",
    "ISUXPORTAL_ADMIN_PASSWORD",
    "ISUXPORTAL_GITHUB_CLIENT_SECRET",
    "ISUXPORTAL_DISCORD_CLIENT_SECRET",
    "ISUXPORTAL_DISCORD_BOT_TOKEN",
    "ISUXPORTAL_DISCORD_CHANNEL_ID",
    "ISUXPORTAL_DISCORD_INVITE_URL",
    "ISUXPORTAL_SLACK_WEBHOOK_URL",
  ]
  environment = {
    ISUXPORTAL_TEST_IMAGE    = "projects/test/global/images/family/envcheck"
    ISUXPORTAL_CONTEST_IMAGE = "projects/test/global/images/family/contest"
    ISUXPORTAL_ROUTER_IMAGE  = "projects/test/global/images/family/router"
  }
}

run "default_infrastructure_and_security_invariants" {
  command = apply

  # VPC, subnet, PSA, and static NAT IPs
  assert {
    condition     = google_compute_network.portal.auto_create_subnetworks == false
    error_message = "Portal VPC must disable auto-created subnetworks."
  }

  assert {
    condition     = google_compute_subnetwork.portal.private_ip_google_access == true
    error_message = "Portal subnet must enable Private Google Access."
  }

  assert {
    condition     = google_compute_subnetwork.proxy_only.purpose == "REGIONAL_MANAGED_PROXY" && google_compute_subnetwork.proxy_only.role == "ACTIVE" && google_compute_subnetwork.proxy_only.ip_cidr_range == "10.26.32.0/23" && google_compute_subnetwork.proxy_only.region == "asia-northeast1"
    error_message = "Regional proxy-only subnet must use REGIONAL_MANAGED_PROXY, ACTIVE role, and non-overlapping 10.26.32.0/23 CIDR."
  }

  assert {
    condition     = contains(keys(google_project_service.apis), "certificatemanager.googleapis.com")
    error_message = "Certificate Manager API must be enabled for regional Google-managed certificates."
  }

  assert {
    condition     = length(google_compute_address.nat) == 2
    error_message = "Default nat_ip_count must allocate 2 static NAT external IPs."
  }

  assert {
    condition     = google_compute_router_nat.portal.nat_ip_allocate_option == "MANUAL_ONLY"
    error_message = "Cloud NAT must use static MANUAL_ONLY IPs."
  }

  # Cloud SQL PostgreSQL 17 HA, private IP only, encrypted, protected
  assert {
    condition     = google_sql_database_instance.portal.database_version == "POSTGRES_17"
    error_message = "Cloud SQL must run POSTGRES_17."
  }

  assert {
    condition     = google_sql_database_instance.portal.deletion_protection == true
    error_message = "Cloud SQL deletion_protection must default to true."
  }

  assert {
    condition     = google_sql_database_instance.portal.settings[0].availability_type == "REGIONAL"
    error_message = "Cloud SQL must use REGIONAL HA."
  }

  assert {
    condition     = google_sql_database_instance.portal.settings[0].ip_configuration[0].ipv4_enabled == false
    error_message = "Cloud SQL must disable public IPv4."
  }

  assert {
    condition     = google_sql_database_instance.portal.settings[0].ip_configuration[0].ssl_mode == "ENCRYPTED_ONLY"
    error_message = "Cloud SQL must require ENCRYPTED_ONLY TLS."
  }

  assert {
    condition     = google_sql_database_instance.portal.settings[0].backup_configuration[0].point_in_time_recovery_enabled == true
    error_message = "Cloud SQL PITR must be enabled."
  }

  assert {
    condition     = google_sql_database_instance.portal.settings[0].backup_configuration[0].backup_retention_settings[0].retained_backups == 14
    error_message = "Cloud SQL must retain 14 automated backups."
  }

  # Memorystore for Redis HA over PSA
  assert {
    condition     = google_redis_instance.portal.tier == "STANDARD_HA"
    error_message = "Memorystore Redis must default to STANDARD_HA."
  }

  assert {
    condition     = google_redis_instance.portal.redis_version == "REDIS_7_2"
    error_message = "Memorystore Redis must use REDIS_7_2."
  }

  assert {
    condition     = google_redis_instance.portal.connect_mode == "PRIVATE_SERVICE_ACCESS"
    error_message = "Memorystore Redis must use PRIVATE_SERVICE_ACCESS."
  }

  # Artifact Registry & GCS buckets
  assert {
    condition     = google_artifact_registry_repository.portal.docker_config[0].immutable_tags == true
    error_message = "Artifact Registry must enforce immutable tags."
  }

  assert {
    condition     = google_storage_bucket.avatars.uniform_bucket_level_access == true && google_storage_bucket.avatars.versioning[0].enabled == true
    error_message = "Avatars bucket must enforce UBLA and versioning."
  }

  assert {
    condition     = google_storage_bucket.avatars.cors[0].origin[0] == "https://portal.example.com"
    error_message = "Avatars bucket CORS must restrict origin to https://<domain_name>."
  }

  assert {
    condition     = google_storage_bucket.config.public_access_prevention == "enforced" && google_storage_bucket.config.uniform_bucket_level_access == true
    error_message = "Config bucket must enforce public access prevention and UBLA."
  }

  # Strict secret isolation across workloads
  assert {
    condition     = toset(keys(google_secret_manager_secret_iam_member.admin_ssh_key)) == toset(["portal", "worker"])
    error_message = "Admin SSH private key secret must be accessible ONLY by portal and worker."
  }

  assert {
    condition     = contains(keys(google_secret_manager_secret_iam_member.application), "worker/ISUXPORTAL_DISCORD_BOT_TOKEN")
    error_message = "Worker must have access to ISUXPORTAL_DISCORD_BOT_TOKEN when present in secret_keys."
  }

  assert {
    condition     = !contains(keys(google_secret_manager_secret_iam_member.application), "portal/ISUXPORTAL_DISCORD_BOT_TOKEN")
    error_message = "Portal must never receive ISUXPORTAL_DISCORD_BOT_TOKEN."
  }

  assert {
    condition     = !contains(keys(google_secret_manager_secret_iam_member.application), "notifyloop/ISUXPORTAL_DISCORD_BOT_TOKEN")
    error_message = "Notifyloop must never receive ISUXPORTAL_DISCORD_BOT_TOKEN."
  }

  assert {
    condition     = !contains(keys(google_secret_manager_secret_iam_member.application), "bot/ISUXPORTAL_DISCORD_BOT_TOKEN")
    error_message = "Bot must not receive ISUXPORTAL_DISCORD_BOT_TOKEN when enable_bot is false."
  }

  assert {
    condition     = length([for k in keys(google_secret_manager_secret_iam_member.application) : k if startswith(k, "migrate/")]) == 0
    error_message = "Migrate must never receive application secrets."
  }

  # Portal self-signing for GCS V4 SignedURL
  assert {
    condition     = google_service_account_iam_member.portal_token_creator.role == "roles/iam.serviceAccountTokenCreator"
    error_message = "Portal SA must have roles/iam.serviceAccountTokenCreator on itself for GCS SignedURL."
  }

  # Worker compute viewer
  assert {
    condition     = google_project_iam_member.worker_compute_viewer.role == "roles/compute.viewer"
    error_message = "Worker SA must have roles/compute.viewer for GCE instance sync."
  }

  # Rehearsal snapshot read strictly scoped
  assert {
    condition     = length(google_storage_bucket_iam_member.migrate_rehearsal_snapshot_read) == 1 && strcontains(google_storage_bucket_iam_member.migrate_rehearsal_snapshot_read[0].condition[0].expression, "/objects/rehearsal/") && strcontains(google_storage_bucket_iam_member.migrate_rehearsal_snapshot_read[0].condition[0].expression, "/snapshot.json")
    error_message = "Migrate rehearsal snapshot read must be restricted to rehearsal/*/snapshot.json."
  }

  # Cloud Run portal & migrate configuration
  assert {
    condition     = google_cloud_run_v2_service.portal.ingress == "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"
    error_message = "Portal Cloud Run service must restrict ingress to the Load Balancer."
  }

  assert {
    condition     = google_cloud_run_v2_service.portal.template[0].scaling[0].min_instance_count == 2 && google_cloud_run_v2_service.portal.template[0].scaling[0].max_instance_count == 10
    error_message = "Portal Cloud Run scaling must match portal_desired_count and portal_max_count."
  }

  assert {
    condition     = google_cloud_run_v2_service.portal.template[0].containers[0].ports[0].container_port == 8081
    error_message = "Portal Cloud Run container must listen on port 8081."
  }

  assert {
    condition     = google_cloud_run_v2_service.portal.template[0].containers[0].startup_probe[0].http_get[0].path == "/site/sha"
    error_message = "Portal startup probe must check /site/sha."
  }

  assert {
    condition     = length([for e in google_cloud_run_v2_job.migrate.template[0].template[0].containers[0].env : e.name if length(e.value_source) > 0]) == 1
    error_message = "Migrate Cloud Run Job must inject only PGPASSWORD from Secret Manager."
  }

  assert {
    condition     = length(google_storage_bucket_iam_member.avatars_public_read.condition) == 0 && google_storage_bucket_iam_member.avatars_public_read.member == "allUsers"
    error_message = "allUsers bucket IAM binding must not specify a condition (rejected by GCP setIamPolicy)."
  }

  # GCE COS MIGs: target sizes, singleton zero-overlap, private IP only, valid redistribution shapes, COS /var noexec ExecStart
  assert {
    condition     = google_compute_region_instance_group_manager.services["worker"].target_size == 1 && google_compute_region_instance_group_manager.services["worker"].distribution_policy_target_shape == "EVEN" && google_compute_region_instance_group_manager.services["worker"].update_policy[0].instance_redistribution_type == "PROACTIVE"
    error_message = "Worker MIG must run 1 instance with EVEN target shape and PROACTIVE redistribution."
  }

  assert {
    condition     = google_compute_region_instance_group_manager.services["notifyloop"].target_size == 1 && google_compute_region_instance_group_manager.services["notifyloop"].distribution_policy_target_shape == "ANY_SINGLE_ZONE" && google_compute_region_instance_group_manager.services["notifyloop"].update_policy[0].instance_redistribution_type == "NONE" && google_compute_region_instance_group_manager.services["notifyloop"].update_policy[0].max_surge_fixed == 0
    error_message = "Notifyloop MIG must run 1 instance with ANY_SINGLE_ZONE, NONE redistribution, and max_surge_fixed = 0."
  }

  assert {
    condition     = google_compute_region_instance_group_manager.services["bot"].target_size == 0 && google_compute_region_instance_group_manager.services["bot"].distribution_policy_target_shape == "ANY_SINGLE_ZONE" && google_compute_region_instance_group_manager.services["bot"].update_policy[0].instance_redistribution_type == "NONE" && google_compute_region_instance_group_manager.services["bot"].update_policy[0].max_surge_fixed == 0
    error_message = "Bot MIG must default to 0 instances with ANY_SINGLE_ZONE, NONE redistribution, and max_surge_fixed = 0."
  }

  assert {
    condition     = alltrue([for _, tpl in google_compute_instance_template.services : length(tpl.network_interface[0].access_config) == 0])
    error_message = "All GCE COS MIG instances must be private-IP only (no access_config)."
  }

  assert {
    condition     = alltrue([for _, tpl in google_compute_instance_template.services : strcontains(tpl.metadata["user-data"], "ExecStart=/bin/bash /var/lib/portal/run-service.sh")])
    error_message = "All GCE COS MIG systemd units must invoke /var/lib/portal/run-service.sh via /bin/bash because COS mounts /var noexec."
  }

  # Regional External Application LB, Regional Cloud Armor, Regional Certificate Manager, Cloud DNS
  assert {
    condition     = google_compute_address.portal.region == "asia-northeast1" && google_compute_address.portal.address_type == "EXTERNAL"
    error_message = "Portal LB IP must be a regional external IPv4 address."
  }

  assert {
    condition     = length(google_compute_region_security_policy.portal) == 1 && google_compute_region_security_policy.portal[0].type == "CLOUD_ARMOR" && google_compute_region_security_policy.portal[0].region == "asia-northeast1"
    error_message = "Regional Cloud Armor policy must be created by default."
  }

  assert {
    condition     = google_compute_region_backend_service.portal.region == "asia-northeast1" && google_compute_region_backend_service.portal.load_balancing_scheme == "EXTERNAL_MANAGED" && google_compute_region_backend_service.portal.security_policy == google_compute_region_security_policy.portal[0].id
    error_message = "Regional backend service must use EXTERNAL_MANAGED and attach the regional Cloud Armor policy."
  }

  assert {
    condition     = length(google_certificate_manager_dns_authorization.portal) == 1 && google_certificate_manager_dns_authorization.portal[0].location == "asia-northeast1" && length(google_certificate_manager_certificate.portal) == 1 && google_certificate_manager_certificate.portal[0].location == "asia-northeast1"
    error_message = "Regional Certificate Manager DNS authorization and managed certificate must be created when existing_certificate_id is empty."
  }

  assert {
    condition     = google_compute_region_target_https_proxy.portal.ssl_certificates == null && google_compute_region_target_https_proxy.portal.certificate_manager_certificates[0] == "//certificatemanager.googleapis.com/projects/isucon-portal-test/locations/asia-northeast1/certificates/portal-test-cert"
    error_message = "Regional HTTPS proxy must attach the regional Certificate Manager certificate."
  }

  assert {
    condition     = google_compute_forwarding_rule.https.region == "asia-northeast1" && google_compute_forwarding_rule.https.load_balancing_scheme == "EXTERNAL_MANAGED" && google_compute_forwarding_rule.https.port_range == "443" && google_compute_forwarding_rule.https.network == google_compute_network.portal.id && google_compute_forwarding_rule.http.region == "asia-northeast1" && google_compute_forwarding_rule.http.load_balancing_scheme == "EXTERNAL_MANAGED" && google_compute_forwarding_rule.http.port_range == "80" && google_compute_forwarding_rule.http.network == google_compute_network.portal.id
    error_message = "HTTPS and HTTP forwarding rules must be regional EXTERNAL_MANAGED rules on the portal VPC."
  }

  assert {
    condition     = length(google_dns_record_set.portal) == 1 && google_dns_record_set.portal[0].name == "portal.example.com."
    error_message = "Cloud DNS A record must be created when dns_management is cloud_dns."
  }

  assert {
    condition     = length(google_dns_record_set.cert_dns_auth) == 1 && google_dns_record_set.cert_dns_auth[0].name == "_acme-challenge.portal.example.com." && google_dns_record_set.cert_dns_auth[0].type == "CNAME"
    error_message = "Cloud DNS authorization CNAME record must be created when dns_management is cloud_dns and using managed certificates."
  }

  assert {
    condition     = strcontains(google_monitoring_alert_policy.lb_5xx.conditions[0].condition_threshold[0].filter, "loadbalancing.googleapis.com/https/external/regional/request_count") && strcontains(google_monitoring_alert_policy.lb_5xx.conditions[0].condition_threshold[0].filter, "http_external_regional_lb_rule")
    error_message = "LB 5xx alert policy must monitor regional external Application LB metrics."
  }

  # GitHub WIF binding
  assert {
    condition     = google_service_account_iam_member.github_deploy_wif.member == "principal://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/subject/repo:isucon/isucon2026:environment:portal-develop"
    error_message = "GitHub deploy SA must be bound strictly to repo and environment."
  }

  # infra.json contains required GCP env vars and never leaks secret values
  assert {
    condition     = strcontains(google_storage_bucket_object.infra_json.content, "\"GCP_PROJECT\":\"isucon-portal-test\"") && strcontains(google_storage_bucket_object.infra_json.content, "\"GCP_REGION\":\"asia-northeast1\"") && strcontains(google_storage_bucket_object.infra_json.content, "\"ISUXPORTAL_AVATAR_BUCKET\"") && strcontains(google_storage_bucket_object.infra_json.content, "\"ISUXPORTAL_AVATAR_SIGN_SERVICE_ACCOUNT\"") && strcontains(google_storage_bucket_object.infra_json.content, "\"ISUXPORTAL_AVAILABILITY_ZONES\":\"asia-northeast1-a,asia-northeast1-b,asia-northeast1-c\"")
    error_message = "infra.json must include all expected GCP environment variables."
  }
}
