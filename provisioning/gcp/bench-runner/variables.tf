variable "project_id" {
  description = "GCP project ID for the bench-runner stack."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid GCP project ID."
  }
}

variable "region" {
  description = "GCP region where bench-runner resources and Cloud Run Job run."
  type        = string
  default     = "asia-northeast1"

  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]+$", var.region))
    error_message = "region must be a valid GCP region name (e.g. asia-northeast1)."
  }
}

variable "name" {
  description = "Base resource name prefix for bench-runner."
  type        = string
  default     = "isucon2026-bench-runner"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,38}[a-z0-9]$", var.name))
    error_message = "name must start with a lowercase letter and contain only lowercase letters, digits, and hyphens."
  }
}

variable "environment" {
  description = "Environment / stack identifier (e.g. dev, staging)."
  type        = string
  default     = "dev"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,15}$", var.environment))
    error_message = "environment must start with a lowercase letter and contain only lowercase letters, digits, and hyphens."
  }
}

variable "enable_apis" {
  description = "Whether to enable required GCP APIs via google_project_service."
  type        = bool
  default     = true
}

variable "image" {
  description = "Container image for the Cloud Run v2 bench job. Update with run.sh image (digest-pinned Artifact Registry image)."
  type        = string
  default     = "mirror.gcr.io/library/debian:bookworm-slim"

  validation {
    condition     = length(trimspace(var.image)) > 0 && !can(regex("\\s", var.image))
    error_message = "image must be a non-empty container image reference without whitespace."
  }
}

variable "shared_network" {
  description = "Optional existing VPC, subnetwork, and static NAT egress IP(s) to reuse instead of creating a dedicated VPC and Cloud NAT."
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
      length(var.shared_network.egress_public_ips) > 0 &&
      alltrue([
        for ip in var.shared_network.egress_public_ips :
        can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", ip))
      ])
    )
    error_message = "shared_network requires non-empty network, subnetwork, and at least one IPv4 address in egress_public_ips."
  }
}

variable "subnet_cidr" {
  description = "CIDR block for the dedicated bench-runner subnetwork (used only when shared_network is null)."
  type        = string
  default     = "10.81.0.0/24"

  validation {
    condition     = can(cidrnetmask(var.subnet_cidr))
    error_message = "subnet_cidr must be a valid IPv4 CIDR block."
  }
}

variable "router_public_network" {
  description = "Optional contest Router public VPC name or self_link. When set, creates a firewall rule allowing the bench-runner static egress IP(s) to reach TCP/8080 on router_target_tags."
  type        = string
  default     = null
}

variable "router_target_tags" {
  description = "Network tags on contest Router VMs targeted by the optional TCP/8080 ingress firewall rule."
  type        = list(string)
  default     = ["isucon2026-router-public", "isucon-router"]

  validation {
    condition     = length(var.router_target_tags) > 0
    error_message = "router_target_tags must contain at least one network tag."
  }
}

variable "result_retention_days" {
  description = "Number of days to retain objects under runs/ and host-stats/ in the results GCS bucket."
  type        = number
  default     = 90

  validation {
    condition     = var.result_retention_days >= 1 && floor(var.result_retention_days) == var.result_retention_days
    error_message = "result_retention_days must be a positive integer."
  }
}

variable "image_retention_count" {
  description = "Number of most recent benchmark image versions to retain in Artifact Registry."
  type        = number
  default     = 30

  validation {
    condition     = var.image_retention_count >= 1 && floor(var.image_retention_count) == var.image_retention_count
    error_message = "image_retention_count must be a positive integer."
  }
}

variable "cpu" {
  description = "vCPU limit for the Cloud Run v2 bench job container (matches production Supervisor)."
  type        = string
  default     = "4"

  validation {
    condition     = contains(["1", "2", "4", "6", "8"], var.cpu)
    error_message = "cpu must be a supported Cloud Run v2 CPU count (1, 2, 4, 6, or 8)."
  }
}

variable "memory" {
  description = "Memory limit for the Cloud Run v2 bench job container (matches production Supervisor)."
  type        = string
  default     = "8Gi"

  validation {
    condition     = can(regex("^[1-9][0-9]*(Mi|Gi)$", var.memory))
    error_message = "memory must be a valid Cloud Run memory quantity (e.g. 8Gi)."
  }
}

variable "timeout" {
  description = "Maximum execution duration for a single Cloud Run v2 bench job run."
  type        = string
  default     = "1800s"

  validation {
    condition     = can(regex("^[1-9][0-9]*s$", var.timeout))
    error_message = "timeout must be a duration in seconds (e.g. 1800s)."
  }
}

variable "bucket_force_destroy" {
  description = "Allow Terraform destroy to delete the results bucket even when it contains objects."
  type        = bool
  default     = true
}

variable "default_scale" {
  description = "Default benchmark dataset scale passed to isureal-bench."
  type        = string
  default     = "large"

  validation {
    condition     = contains(["small", "large"], var.default_scale)
    error_message = "default_scale must be either small or large."
  }
}

variable "default_target" {
  description = "Optional default benchmark target IP/host (overridden per execution by run.sh)."
  type        = string
  default     = ""
}

variable "default_host" {
  description = "Optional default benchmark HTTP Host header (overridden per execution by run.sh)."
  type        = string
  default     = ""
}

variable "default_run_id" {
  description = "Optional default run ID (overridden per execution by run.sh)."
  type        = string
  default     = ""
}
