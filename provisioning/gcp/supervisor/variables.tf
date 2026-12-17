variable "project_id" {
  description = "GCP project ID for the Supervisor stack."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid GCP project ID."
  }
}

variable "region" {
  description = "GCP region for Supervisor workers and Artifact Registry."
  type        = string
  default     = "asia-northeast1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a valid GCP region name."
  }
}

variable "zones" {
  description = "Zones within var.region for Supervisor worker placement."
  type        = list(string)
  default     = ["asia-northeast1-a"]

  validation {
    condition     = length(var.zones) > 0 && length(distinct(var.zones)) == length(var.zones) && alltrue([for z in var.zones : startswith(z, "${var.region}-")])
    error_message = "zones must be a non-empty list of unique zones belonging to region."
  }
}

variable "name" {
  description = "Base resource name prefix for Supervisor resources."
  type        = string
  default     = "isucon2026-supervisor"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,36}[a-z0-9]$", var.name))
    error_message = "name must start with a lowercase letter and contain only lowercase letters, digits, and hyphens."
  }
}

variable "environment" {
  description = "Environment / stack identifier (e.g. portal-dev, trial)."
  type        = string
  default     = "portal-dev"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,19}$", var.environment))
    error_message = "environment must start with a lowercase letter and contain only lowercase letters, digits, and hyphens."
  }
}

variable "enable_apis" {
  description = "Whether to enable required GCP APIs via google_project_service."
  type        = bool
  default     = true
}

variable "image" {
  description = "Default digest-pinned Supervisor container image (<repo>@sha256:<64hex>)."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9./:_-]+@sha256:[a-f0-9]{64}$", var.image))
    error_message = "image must be pinned by sha256 digest."
  }
}

variable "team_images" {
  description = "Optional per-team digest-pinned image overrides (map of team ID -> image@sha256:...)."
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for _, img in var.team_images : can(regex("^[a-zA-Z0-9./:_-]+@sha256:[a-f0-9]{64}$", img))
    ])
    error_message = "Every image in team_images must be pinned by sha256 digest."
  }
}

variable "portal_endpoint" {
  description = "Default portal HTTPS endpoint URL polled by the Supervisor."
  type        = string

  validation {
    condition     = can(regex("^https://[^@\\s/]+(/[^\\s]*)?$", var.portal_endpoint))
    error_message = "portal_endpoint must be an HTTPS URL without credentials."
  }
}

variable "team_endpoints" {
  description = "Optional per-team portal HTTPS endpoint overrides (map of team ID -> https://...)."
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for _, url in var.team_endpoints : can(regex("^https://[^@\\s/]+(/[^\\s]*)?$", url))
    ])
    error_message = "Every URL in team_endpoints must be an HTTPS URL without credentials."
  }
}

variable "token_secret_id" {
  description = "Google Secret Manager secret ID storing ISUXPORTAL_BENCH_TOKEN (record secret name only; never commit secret values)."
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
  description = "Secret Manager version to access at boot."
  type        = string
  default     = "latest"
}

variable "token_secret_json_key" {
  description = "Optional JSON key name if token_secret_id stores a JSON object instead of a raw token string."
  type        = string
  default     = null
}

variable "instance_name" {
  description = "ISUXPORTAL_SUPERVISOR_INSTANCE_NAME sent to the portal (empty string for shared pools polling all zones)."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]*$", var.instance_name))
    error_message = "instance_name must contain only letters, digits, hyphens, and underscores."
  }
}

variable "team_ids" {
  description = "Optional list of team IDs to create dedicated per-team Supervisor MIGs. When empty, creates a single shared pool MIG."
  type        = list(string)
  default     = []

  validation {
    condition     = length(distinct(var.team_ids)) == length(var.team_ids) && alltrue([for id in var.team_ids : can(regex("^[1-9][0-9]*$", id))])
    error_message = "team_ids must contain unique positive integer strings."
  }
}

variable "desired_count" {
  description = "Target number of worker VMs per Supervisor MIG."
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
  description = "Boot disk type for Supervisor worker VMs."
  type        = string
  default     = "hyperdisk-balanced"
}

variable "boot_disk_size_gb" {
  description = "Boot disk size in GiB for Supervisor worker VMs."
  type        = number
  default     = 30
}

variable "shared_network" {
  description = "Optional existing VPC, subnetwork, and static NAT egress IP(s) (e.g. Portal VPC) to reuse instead of creating a dedicated VPC and Cloud NAT."
  type = object({
    network           = string
    subnetwork        = string
    egress_public_ips = list(string)
  })
  default = null

  validation {
    condition = var.shared_network == null ? true : (
      length(trimspace(var.shared_network.network)) > 0 &&
      length(trimspace(var.shared_network.subnetwork)) > 0 &&
      alltrue([
        for ip in var.shared_network.egress_public_ips :
        can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", ip))
      ])
    )
    error_message = "shared_network requires non-empty network, subnetwork, and valid IPv4 addresses in egress_public_ips."
  }
}

variable "retain_dedicated_network" {
  description = "Keep dedicated VPC/NAT provisioned during a cutover to shared_network."
  type        = bool
  default     = false
}

variable "assign_public_ip" {
  description = "When true, assign ephemeral external IPv4 addresses directly to worker VMs instead of routing through Cloud NAT."
  type        = bool
  default     = false
}

variable "subnet_cidr" {
  description = "CIDR block for the dedicated Supervisor subnetwork."
  type        = string
  default     = "10.80.0.0/22"

  validation {
    condition     = can(cidrnetmask(var.subnet_cidr))
    error_message = "subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "router_public_network" {
  description = "Optional contest Router public VPC name or self_link. When set with static egress IPs, creates a firewall rule allowing TCP/8080 from egress_public_ips."
  type        = string
  default     = null
}

variable "router_target_tags" {
  description = "Network tags on contest Router VMs targeted by the optional TCP/8080 ingress firewall rule."
  type        = list(string)
  default     = ["isucon2026-router-public", "isucon-router"]
}

variable "benchmark_scale" {
  description = "Optional dataset scale passed to isureal-bench (small or large)."
  type        = string
  default     = "large"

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
}

variable "benchmark_images" {
  description = "Optional ISUXBENCH_IMAGES path or HTTPS URL (e.g. /opt/isucon/photos/merged.zip)."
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
  description = "Optional ISUXBENCH_IMAGE_DIGESTS path or HTTPS URL (e.g. /opt/isucon/photos/image-digests-large.bin)."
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
  description = "When true (and target_overrides is empty), reject jobs missing --host from portal Router registration."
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
}

variable "max_surge_fixed" {
  description = "MIG update policy max_surge_fixed (0 enforces stop-before-start)."
  type        = number
  default     = 0
}

variable "max_unavailable_fixed" {
  description = "Optional MIG update policy max_unavailable_fixed (defaults to number of zones)."
  type        = number
  default     = null
}

variable "image_retention_count" {
  description = "Number of most recent Supervisor images to keep in Artifact Registry."
  type        = number
  default     = 30

  validation {
    condition     = var.image_retention_count >= 1 && floor(var.image_retention_count) == var.image_retention_count
    error_message = "image_retention_count must be a positive integer."
  }
}
