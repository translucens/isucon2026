variable "project_id" {
  description = "Dedicated GCP project ID hosting the portal infrastructure."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid GCP project ID (6-30 lowercase letters, digits, or hyphens)."
  }
}

variable "name" {
  description = "Environment prefix for portal resources (e.g. portal-develop, portal-production)."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,23}$", var.name))
    error_message = "name must be 2-24 lowercase letters, digits, or hyphens starting with a letter."
  }
}

variable "region" {
  description = "GCP region for portal workloads and data services."
  type        = string
  default     = "asia-northeast1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a valid GCP region identifier (e.g. asia-northeast1)."
  }
}

variable "availability_zones" {
  description = "Distinct GCP zones in var.region used for contestant VMs, Memorystore HA, and regional MIGs."
  type        = list(string)
  default     = ["asia-northeast1-a", "asia-northeast1-b", "asia-northeast1-c"]

  validation {
    condition = (
      length(var.availability_zones) >= 2 &&
      length(distinct(var.availability_zones)) == length(var.availability_zones) &&
      alltrue([for z in var.availability_zones : startswith(z, "${var.region}-")])
    )
    error_message = "availability_zones must contain at least two distinct zones within var.region."
  }
}

variable "vpc_cidr" {
  description = "Canonical IPv4 /16 CIDR allocated to the dedicated portal VPC."
  type        = string
  default     = "10.26.0.0/16"

  validation {
    condition     = can(regex("^(?:[0-9]{1,3}\\.){2}0\\.0/16$", var.vpc_cidr)) && can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a canonical IPv4 /16 CIDR block (e.g. 10.26.0.0/16)."
  }
}

variable "proxy_only_subnet_cidr" {
  description = "Optional IPv4 CIDR for the regional proxy-only subnet (REGIONAL_MANAGED_PROXY). Defaults to cidrsubnet(var.vpc_cidr, 7, 16) (e.g. 10.26.32.0/23)."
  type        = string
  default     = ""

  validation {
    condition = (
      var.proxy_only_subnet_cidr == "" ||
      try(
        can(regex("^(?:[0-9]{1,3}\\.){3}[0-9]{1,3}/[0-9]{1,2}$", var.proxy_only_subnet_cidr)) &&
        can(cidrhost(var.proxy_only_subnet_cidr, 0)) &&
        tonumber(split("/", var.proxy_only_subnet_cidr)[1]) >= 16 &&
        tonumber(split("/", var.proxy_only_subnet_cidr)[1]) <= 26,
        false
      )
    )
    error_message = "proxy_only_subnet_cidr must be empty or a valid IPv4 CIDR block with prefix length between /16 and /26 (e.g. 10.26.32.0/23)."
  }
}

variable "nat_ip_count" {
  description = "Number of static external IP addresses reserved for Cloud NAT egress (1 or 2)."
  type        = number
  default     = 2

  validation {
    condition     = contains([1, 2], var.nat_ip_count)
    error_message = "nat_ip_count must be 1 or 2."
  }
}

variable "domain_name" {
  description = "Public FQDN for the portal HTTPS endpoint."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", var.domain_name))
    error_message = "domain_name must be a valid lowercase FQDN."
  }
}

variable "dns_management" {
  description = "DNS management mode: cloud_dns creates Cloud DNS A and Certificate Manager DNS authorization records; external leaves DNS records outside Terraform."
  type        = string
  default     = "cloud_dns"

  validation {
    condition     = contains(["cloud_dns", "external"], var.dns_management)
    error_message = "dns_management must be \"cloud_dns\" or \"external\"."
  }
}

variable "cloud_dns_zone_name" {
  description = "Existing Cloud DNS managed zone name when dns_management is \"cloud_dns\"."
  type        = string
  default     = ""

  validation {
    condition     = var.dns_management != "cloud_dns" || trimspace(var.cloud_dns_zone_name) != ""
    error_message = "cloud_dns_zone_name is required when dns_management is \"cloud_dns\"."
  }
}

variable "existing_certificate_id" {
  description = "Optional existing regional GCP Compute SSL certificate (regions/<region>/sslCertificates/<name>) or regional Certificate Manager certificate (locations/<region>/certificates/<name>) resource ID/self_link to reuse instead of creating a regional Google-managed Certificate Manager certificate."
  type        = string
  default     = ""

  validation {
    condition = (
      var.existing_certificate_id == "" ||
      can(regex("^(https://www\\.googleapis\\.com/compute/v1/)?projects/[a-z0-9-]+/regions/${var.region}/sslCertificates/[a-z0-9-]+$", var.existing_certificate_id)) ||
      can(regex("^(//certificatemanager\\.googleapis\\.com/)?projects/[a-z0-9-]+/locations/${var.region}/certificates/[a-z0-9-]+$", var.existing_certificate_id))
    )
    error_message = "existing_certificate_id must be a regional Compute SSL certificate (projects/<project>/regions/<region>/sslCertificates/<name>) or regional Certificate Manager certificate (projects/<project>/locations/<region>/certificates/<name>) in var.region."
  }
}

variable "enable_cloud_armor" {
  description = "Attach a regional Cloud Armor security policy (CLOUD_ARMOR) to the portal regional backend service."
  type        = bool
  default     = true
}

variable "github_repository" {
  description = "GitHub repository (owner/repo) authorized to deploy via Workload Identity Federation."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must be in owner/repo format."
  }
}

variable "github_environment" {
  description = "GitHub Actions environment name bound to the WIF deploy service account."
  type        = string

  validation {
    condition     = trimspace(var.github_environment) != ""
    error_message = "github_environment must not be empty."
  }
}

variable "portal_desired_count" {
  description = "Minimum warm Cloud Run instances for the portal service."
  type        = number
  default     = 2

  validation {
    condition     = var.portal_desired_count >= 1 && floor(var.portal_desired_count) == var.portal_desired_count
    error_message = "portal_desired_count must be a positive integer."
  }
}

variable "portal_max_count" {
  description = "Maximum Cloud Run instances for the portal service."
  type        = number
  default     = 10

  validation {
    condition     = var.portal_max_count >= var.portal_desired_count && floor(var.portal_max_count) == var.portal_max_count
    error_message = "portal_max_count must be an integer greater than or equal to portal_desired_count."
  }
}

variable "portal_cpu" {
  description = "CPU limit for the portal Cloud Run v2 container."
  type        = string
  default     = "1"
}

variable "portal_memory" {
  description = "Memory limit for the portal Cloud Run v2 container."
  type        = string
  default     = "1Gi"
}

variable "migrate_cpu" {
  description = "CPU limit for the migrate Cloud Run v2 Job container."
  type        = string
  default     = "1"
}

variable "migrate_memory" {
  description = "Memory limit for the migrate Cloud Run v2 Job container."
  type        = string
  default     = "1Gi"
}

variable "worker_machine_type" {
  description = "GCE machine type for worker, notifyloop, and bot Container-Optimized OS MIG instances."
  type        = string
  default     = "e2-small"
}

variable "initial_image" {
  description = "Bootstrap container image used only when initially creating Cloud Run resources before deploy.sh pins an immutable Artifact Registry digest."
  type        = string
  default     = "us-docker.pkg.dev/cloudrun/container/hello"
}

variable "standby" {
  description = "Standby mode stops worker and notifyloop (and bot unless enable_bot_in_standby is also true)."
  type        = bool
  default     = false
}

variable "enable_bot" {
  description = "Enable the resident Discord gateway bot MIG (requires ISUXPORTAL_DISCORD_BOT_TOKEN in secret_keys)."
  type        = bool
  default     = false
}

variable "enable_bot_in_standby" {
  description = "Keep the Discord bot running during standby mode (effective only when enable_bot is true)."
  type        = bool
  default     = false
}

variable "database_tier" {
  description = "Cloud SQL PostgreSQL 17 machine tier."
  type        = string
  default     = "db-custom-2-7680"
}

variable "database_disk_size_gb" {
  description = "Initial Cloud SQL SSD storage size in GiB (autoresize enabled)."
  type        = number
  default     = 50

  validation {
    condition     = var.database_disk_size_gb >= 10 && floor(var.database_disk_size_gb) == var.database_disk_size_gb
    error_message = "database_disk_size_gb must be an integer >= 10."
  }
}

variable "application_database" {
  description = "PostgreSQL database name used by the portal."
  type        = string
  default     = "isuxportal"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{0,62}$", var.application_database))
    error_message = "application_database must be a lowercase PostgreSQL identifier."
  }
}

variable "database_user" {
  description = "PostgreSQL application user name."
  type        = string
  default     = "isuxportal"

  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{0,62}$", var.database_user))
    error_message = "database_user must be a lowercase PostgreSQL identifier."
  }
}

variable "deletion_protection" {
  description = "Enable deletion protection on Cloud SQL."
  type        = bool
  default     = true
}

variable "redis_tier" {
  description = "Memorystore for Redis tier (STANDARD_HA or BASIC)."
  type        = string
  default     = "STANDARD_HA"

  validation {
    condition     = contains(["STANDARD_HA", "BASIC"], var.redis_tier)
    error_message = "redis_tier must be STANDARD_HA or BASIC."
  }
}

variable "redis_memory_size_gb" {
  description = "Memorystore for Redis memory size in GiB."
  type        = number
  default     = 1

  validation {
    condition     = var.redis_memory_size_gb >= 1 && floor(var.redis_memory_size_gb) == var.redis_memory_size_gb
    error_message = "redis_memory_size_gb must be a positive integer."
  }
}

variable "redis_transit_encryption_mode" {
  description = "Memorystore for Redis transit encryption mode (DISABLED or SERVER_AUTHENTICATION)."
  type        = string
  default     = "DISABLED"

  validation {
    condition     = contains(["DISABLED", "SERVER_AUTHENTICATION"], var.redis_transit_encryption_mode)
    error_message = "redis_transit_encryption_mode must be DISABLED or SERVER_AUTHENTICATION."
  }
}

variable "redis_database" {
  description = "Redis logical database index (0-15)."
  type        = number
  default     = 0

  validation {
    condition     = var.redis_database >= 0 && var.redis_database <= 15 && floor(var.redis_database) == var.redis_database
    error_message = "redis_database must be an integer from 0 to 15."
  }
}

variable "environment" {
  description = "Non-secret portal environment variables. Credentials and Discord invite URLs must use secret_keys instead."
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for k, _ in var.environment : (
        (startswith(k, "ISUXPORTAL_") || contains(["SENTRY_DSN", "MONITOR_ENV"], k)) &&
        !can(regex("SECRET|PASSWORD|TOKEN|PRIVATE_KEY|DATABASE_URL|WEBHOOK_URL", k)) &&
        k != "ISUXPORTAL_DISCORD_INVITE_URL"
      )
    ])
    error_message = "Use secret_keys in Secret Manager for credentials, webhooks, and ISUXPORTAL_DISCORD_INVITE_URL; environment only accepts non-secret ISUXPORTAL_*, SENTRY_DSN, or MONITOR_ENV keys."
  }
}

variable "secret_keys" {
  description = "Environment variable names backed by Google Secret Manager secrets (values populated out-of-band)."
  type        = list(string)
  default = [
    "ISUXPORTAL_SESSION_SECRET",
    "ISUXPORTAL_BYPASS_SECRET",
    "ISUXPORTAL_CHECKER_SECRET",
    "ISUXPORTAL_BENCH_TOKEN",
    "ISUXPORTAL_ADMIN_PASSWORD",
    "ISUXPORTAL_GITHUB_CLIENT_SECRET",
    "ISUXPORTAL_DISCORD_CLIENT_SECRET",
  ]

  validation {
    condition = alltrue([
      for k in [
        "ISUXPORTAL_SESSION_SECRET",
        "ISUXPORTAL_BYPASS_SECRET",
        "ISUXPORTAL_CHECKER_SECRET",
        "ISUXPORTAL_BENCH_TOKEN",
        "ISUXPORTAL_ADMIN_PASSWORD",
      ] : contains(var.secret_keys, k)
    ])
    error_message = "Required authentication secrets (ISUXPORTAL_SESSION_SECRET, ISUXPORTAL_BYPASS_SECRET, ISUXPORTAL_CHECKER_SECRET, ISUXPORTAL_BENCH_TOKEN, ISUXPORTAL_ADMIN_PASSWORD) cannot be omitted from secret_keys."
  }

  validation {
    condition     = alltrue([for k in var.secret_keys : can(regex("^[A-Z][A-Z0-9_]*$", k))])
    error_message = "Every entry in secret_keys must be an uppercase environment variable name."
  }

  validation {
    condition     = !var.enable_bot || contains(var.secret_keys, "ISUXPORTAL_DISCORD_BOT_TOKEN")
    error_message = "enable_bot requires ISUXPORTAL_DISCORD_BOT_TOKEN in secret_keys."
  }

  validation {
    condition     = alltrue([for k in var.secret_keys : !contains(keys(var.environment), k)])
    error_message = "Keys listed in secret_keys must not also be set in plaintext environment."
  }
}

variable "enable_rehearsal_bucket_read" {
  description = "Grant the migrate service account read access to rehearsal/*/snapshot.json objects in the config bucket."
  type        = bool
  default     = true
}

variable "alert_notification_channels" {
  description = "Existing Cloud Monitoring notification channel resource names for alert policies."
  type        = list(string)
  default     = []
}

variable "alert_email_address" {
  description = "Optional email address to create a Cloud Monitoring email notification channel."
  type        = string
  default     = ""
}
