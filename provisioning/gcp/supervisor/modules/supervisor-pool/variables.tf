variable "project_id" {
  description = "GCP project ID where the Supervisor MIG runs."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid GCP project ID."
  }
}

variable "region" {
  description = "GCP region for the Regional Managed Instance Group."
  type        = string
  default     = "asia-northeast1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a valid GCP region name."
  }
}

variable "zones" {
  description = "Zones within var.region across which the Supervisor MIG distributes worker VMs."
  type        = list(string)

  validation {
    condition     = length(var.zones) > 0 && length(distinct(var.zones)) == length(var.zones) && alltrue([for z in var.zones : startswith(z, "${var.region}-")])
    error_message = "zones must be a non-empty list of unique zones belonging to region."
  }
}

variable "name" {
  description = "Base name for the Supervisor pool MIG, instance template, and service account."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,40}[a-z0-9]$", var.name))
    error_message = "name must start with a lowercase letter and contain only lowercase letters, digits, and hyphens."
  }
}

variable "environment" {
  description = "Environment label (e.g. dev, production)."
  type        = string
  default     = "dev"
}

variable "image" {
  description = "Digest-pinned container image for isuxportal-supervisor + isureal-bench."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9./:_-]+@sha256:[a-f0-9]{64}$", var.image))
    error_message = "image must be pinned by sha256 digest."
  }
}

variable "portal_endpoint" {
  description = "Portal HTTPS endpoint URL polled by the Supervisor (without embedded credentials)."
  type        = string

  validation {
    condition     = can(regex("^https://[^@\\s/]+(/[^\\s]*)?$", var.portal_endpoint))
    error_message = "portal_endpoint must be an HTTPS URL without credentials."
  }
}

variable "token_secret_id" {
  description = "Google Secret Manager secret ID holding ISUXPORTAL_BENCH_TOKEN (record secret name only; never commit secret values)."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{1,255}$", var.token_secret_id))
    error_message = "token_secret_id must be a valid Secret Manager secret ID."
  }
}

variable "token_secret_project_id" {
  description = "Optional GCP project ID owning token_secret_id (defaults to var.project_id)."
  type        = string
  default     = null
}

variable "token_secret_version" {
  description = "Secret Manager secret version to read at boot."
  type        = string
  default     = "latest"

  validation {
    condition     = can(regex("^(latest|[1-9][0-9]*)$", var.token_secret_version))
    error_message = "token_secret_version must be 'latest' or a positive integer."
  }
}

variable "token_secret_json_key" {
  description = "Optional JSON key name to extract when the secret payload is a JSON object (null means raw token string)."
  type        = string
  default     = null

  validation {
    condition     = var.token_secret_json_key == null ? true : can(regex("^[A-Za-z0-9_]+$", var.token_secret_json_key))
    error_message = "token_secret_json_key must contain only letters, digits, and underscores."
  }
}

variable "instance_name" {
  description = "ISUXPORTAL_SUPERVISOR_INSTANCE_NAME sent to the portal (empty string for shared/production pools)."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]*$", var.instance_name))
    error_message = "instance_name must contain only letters, digits, hyphens, and underscores."
  }
}

variable "team_id" {
  description = "Optional ISUXPORTAL_SUPERVISOR_TEAM_ID restricting the worker to a single team."
  type        = string
  default     = null

  validation {
    condition     = var.team_id == null ? true : can(regex("^[1-9][0-9]*$", var.team_id))
    error_message = "team_id must be a positive integer string."
  }
}

variable "desired_count" {
  description = "Target number of Supervisor worker VMs in the Regional MIG."
  type        = number
  default     = 1

  validation {
    condition     = var.desired_count >= 0 && floor(var.desired_count) == var.desired_count
    error_message = "desired_count must be a non-negative integer."
  }
}

variable "machine_type" {
  description = "GCE machine type for Supervisor workers (default c4-highcpu-4: 4 vCPU / 8 GiB RAM)."
  type        = string
  default     = "c4-highcpu-4"
}

variable "cos_image" {
  description = "Container-Optimized OS image family or self_link."
  type        = string
  default     = "cos-cloud/cos-stable"
}

variable "boot_disk_type" {
  description = "Boot disk type for Supervisor worker VMs (hyperdisk-balanced is required for c4-* shapes)."
  type        = string
  default     = "hyperdisk-balanced"
}

variable "boot_disk_size_gb" {
  description = "Boot disk size in GiB for Supervisor worker VMs."
  type        = number
  default     = 30

  validation {
    condition     = var.boot_disk_size_gb >= 10 && floor(var.boot_disk_size_gb) == var.boot_disk_size_gb
    error_message = "boot_disk_size_gb must be an integer >= 10."
  }
}

variable "network" {
  description = "VPC network name or self_link for Supervisor worker VMs."
  type        = string
}

variable "subnetwork" {
  description = "Subnetwork name or self_link for Supervisor worker VMs."
  type        = string
}

variable "assign_public_ip" {
  description = "When true, assign an ephemeral external IPv4 directly to each worker VM (no NAT). When false, workers are private and rely on Cloud NAT."
  type        = bool
  default     = false
}

variable "benchmark_scale" {
  description = "Optional dataset scale passed to isureal-bench (--scale small|large)."
  type        = string
  default     = null

  validation {
    condition     = var.benchmark_scale == null ? true : contains(["small", "large"], var.benchmark_scale)
    error_message = "benchmark_scale must be small or large."
  }
}

variable "benchmark_timeout" {
  description = "Optional Go duration passed to isureal-bench (--timeout, e.g. 300s)."
  type        = string
  default     = null

  validation {
    condition     = var.benchmark_timeout == null ? true : can(regex("^[0-9]+(ms|s|m|h)$", var.benchmark_timeout))
    error_message = "benchmark_timeout must be a Go duration such as 300s."
  }
}

variable "hard_timeout" {
  description = "ISUXPORTAL_SUPERVISOR_HARD_TIMEOUT in seconds."
  type        = number
  default     = 210

  validation {
    condition     = var.hard_timeout >= 1 && floor(var.hard_timeout) == var.hard_timeout
    error_message = "hard_timeout must be a positive integer."
  }
}

variable "benchmark_images" {
  description = "Optional ISUXBENCH_IMAGES value (absolute path inside the image or HTTPS URL)."
  type        = string
  default     = null

  validation {
    condition = var.benchmark_images == null ? true : can(
      regex("^(/[a-zA-Z0-9._/-]+|https://[a-zA-Z0-9._~:/?#@!$&'()*+,;=%-]+)$", var.benchmark_images)
    )
    error_message = "benchmark_images must be an absolute path in the image or an HTTPS URL."
  }
}

variable "benchmark_image_digests" {
  description = "Optional ISUXBENCH_IMAGE_DIGESTS value (absolute path inside the image or HTTPS URL)."
  type        = string
  default     = null

  validation {
    condition = var.benchmark_image_digests == null ? true : can(
      regex("^(/[a-zA-Z0-9._/-]+|https://[a-zA-Z0-9._~:/?#@!$&'()*+,;=%-]+)$", var.benchmark_image_digests)
    )
    error_message = "benchmark_image_digests must be an absolute path in the image or an HTTPS URL."
  }
}

variable "require_router_registration" {
  description = "When true (and target_overrides is empty), reject jobs that do not pass --host <host> from portal Router registration."
  type        = bool
  default     = false
}

variable "target_overrides" {
  description = "Optional map from app IPv4 address (ISUXBENCH_TARGET) to { target = Router IPv4, host = HTTP Host }."
  type = map(object({
    target = string
    host   = string
  }))
  default = {}

  validation {
    condition = alltrue([
      for addr, route in var.target_overrides : (
        can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", addr)) &&
        can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", route.target)) &&
        can(regex("^[a-zA-Z0-9.-]+$", route.host))
      )
    ])
    error_message = "target_overrides must map IPv4 addresses to Router IPv4 addresses and safe Hostnames."
  }
}

variable "max_surge_fixed" {
  description = "MIG rolling update max_surge_fixed (0 enforces stop-before-start so duplicate workers do not overlap)."
  type        = number
  default     = 0

  validation {
    condition     = var.max_surge_fixed >= 0 && floor(var.max_surge_fixed) == var.max_surge_fixed
    error_message = "max_surge_fixed must be a non-negative integer."
  }
}

variable "max_unavailable_fixed" {
  description = "MIG rolling update max_unavailable_fixed. When null, defaults to max(1, length(var.zones)) as required by Regional MIGs."
  type        = number
  default     = null

  validation {
    condition     = var.max_unavailable_fixed == null ? true : (var.max_unavailable_fixed >= 0 && floor(var.max_unavailable_fixed) == var.max_unavailable_fixed)
    error_message = "max_unavailable_fixed must be a non-negative integer."
  }
}

variable "artifact_registry_repository" {
  description = "Optional Artifact Registry repository to grant roles/artifactregistry.reader to the worker service account."
  type = object({
    project    = string
    location   = string
    repository = string
  })
  default = null
}

variable "create_service_account" {
  description = "When true, the module creates a dedicated minimal worker service account and its IAM bindings. Set to false when passing a caller-managed service_account_email."
  type        = bool
  default     = true
}

variable "service_account_email" {
  description = "Pre-existing service account email used when create_service_account is false."
  type        = string
  default     = null
}

variable "network_tags" {
  description = "Optional network tags attached to worker VMs."
  type        = list(string)
  default     = []
}

variable "labels" {
  description = "Additional labels merged onto Supervisor worker resources."
  type        = map(string)
  default     = {}
}
