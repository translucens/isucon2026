variable "project_id" {
  description = "GCP project ID for the production Supervisor pool."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid GCP project ID."
  }
}

variable "region" {
  description = "GCP region for the production Supervisor pool."
  type        = string
  default     = "asia-northeast1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a valid GCP region name."
  }
}

variable "zones" {
  description = "Three distinct zones within var.region for production high-availability Supervisor placement."
  type        = list(string)
  default     = ["asia-northeast1-a", "asia-northeast1-b", "asia-northeast1-c"]

  validation {
    condition     = length(var.zones) == 3 && length(distinct(var.zones)) == 3 && alltrue([for z in var.zones : startswith(z, "${var.region}-")])
    error_message = "Production Supervisor requires exactly three distinct zones belonging to region."
  }
}

variable "name" {
  description = "Resource name prefix for the production Supervisor pool."
  type        = string
  default     = "isucon2026-production-supervisor"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,40}[a-z0-9]$", var.name))
    error_message = "name must start with a lowercase letter and contain only lowercase letters, digits, and hyphens."
  }
}

variable "enable_apis" {
  description = "Whether to enable required GCP APIs via google_project_service."
  type        = bool
  default     = true
}

variable "portal_endpoint" {
  description = "Production portal HTTPS endpoint URL polled by the Supervisor."
  type        = string

  validation {
    condition     = can(regex("^https://[^@\\s/]+(/[^\\s]*)?$", var.portal_endpoint))
    error_message = "portal_endpoint must be an HTTPS URL without credentials."
  }
}

variable "image" {
  description = "Digest-pinned production Supervisor container image containing bundled photo archive and image digests."
  type        = string

  validation {
    condition     = can(regex("^[a-zA-Z0-9./:_-]+@sha256:[a-f0-9]{64}$", var.image))
    error_message = "image must be pinned by sha256 digest."
  }
}

variable "token_secret_id" {
  description = "Google Secret Manager secret ID holding the production ISUXPORTAL_BENCH_TOKEN (name only; never commit secret values)."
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
  description = "Secret Manager version to read at boot."
  type        = string
  default     = "latest"
}

variable "token_secret_json_key" {
  description = "Optional JSON key name if the production secret stores a JSON object."
  type        = string
  default     = null
}

variable "desired_count" {
  description = "Number of production Supervisor worker VMs distributed across the three zones."
  type        = number
  default     = 3

  validation {
    condition     = var.desired_count >= 1 && floor(var.desired_count) == var.desired_count
    error_message = "desired_count must be a positive integer."
  }
}

variable "machine_type" {
  description = "GCE machine type for production Supervisor workers (default c4-highcpu-4: 4 vCPU / 8 GiB RAM)."
  type        = string
  default     = "c4-highcpu-4"
}

variable "cos_image" {
  description = "Container-Optimized OS image family or self_link."
  type        = string
  default     = "cos-cloud/cos-stable"
}

variable "boot_disk_type" {
  description = "Boot disk type for production Supervisor worker VMs."
  type        = string
  default     = "hyperdisk-balanced"
}

variable "boot_disk_size_gb" {
  description = "Boot disk size in GiB for production Supervisor worker VMs."
  type        = number
  default     = 30
}

variable "portal_network" {
  description = "Optional existing production Portal VPC name or self_link. When set, creates a dedicated Supervisor subnetwork inside it; when null, creates an isolated VPC."
  type        = string
  default     = null
}

variable "subnet_cidr" {
  description = "CIDR block for the production Supervisor pool subnetwork (supports hundreds of worker VMs)."
  type        = string
  default     = "10.27.48.0/20"

  validation {
    condition     = can(cidrnetmask(var.subnet_cidr))
    error_message = "subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "assign_public_ip" {
  description = "Assign an external IP directly to each production worker VM so benchmark traffic bypasses Portal NAT."
  type        = bool
  default     = true
}

variable "benchmark_timeout" {
  description = "Go duration passed to isureal-bench (--timeout)."
  type        = string
  default     = "300s"
}

variable "hard_timeout" {
  description = "ISUXPORTAL_SUPERVISOR_HARD_TIMEOUT in seconds."
  type        = number
  default     = 310
}

variable "benchmark_images" {
  description = "Bundled photo archive path inside the Supervisor container image."
  type        = string
  default     = "/opt/isucon/photos/merged.zip"
}

variable "benchmark_image_digests" {
  description = "Bundled initial dataset image digests path inside the Supervisor container image."
  type        = string
  default     = "/opt/isucon/photos/image-digests-large.bin"
}

variable "artifact_registry_repository" {
  description = "Optional existing Artifact Registry repository to grant pull access to the production worker SA (if image is hosted in a separate project/repo)."
  type = object({
    project    = string
    location   = string
    repository = string
  })
  default = null
}

variable "create_artifact_registry" {
  description = "Whether to create a dedicated production Artifact Registry Docker repository."
  type        = bool
  default     = true
}

variable "image_retention_count" {
  description = "Number of most recent Supervisor images to keep in the production Artifact Registry repository."
  type        = number
  default     = 30
}
