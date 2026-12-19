variable "project_id" {
  description = "Dedicated GCP project ID for the ISUCON 2026 contest environment."
  type        = string

  validation {
    condition     = length(trimspace(var.project_id)) > 0
    error_message = "project_id must be non-empty."
  }
}

variable "region" {
  description = "GCP region for VPC subnets and regional addresses."
  type        = string
  default     = "us-west1"
}

variable "zone" {
  description = "GCP zone for contest VM instances."
  type        = string
  default     = "us-west1-a"
}

variable "image_project_id" {
  description = "GCP project hosting Packer images (defaults to project_id when empty)."
  type        = string
  default     = ""
}

variable "team_count" {
  description = "Number of team environments to provision in the shared VPCs (1..15)."
  type        = number
  default     = 1

  validation {
    condition     = floor(var.team_count) == var.team_count && var.team_count >= 1 && var.team_count <= 15
    error_message = "team_count must be an integer between 1 and 15."
  }
}

variable "disabled_instance_teams" {
  description = "Team numbers whose networks are kept while VM instances are omitted."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for n in var.disabled_instance_teams : floor(n) == n && n >= 1 && n <= 15])
    error_message = "disabled_instance_teams entries must be integers between 1 and 15."
  }
}

variable "independent_tls_teams" {
  description = "Team numbers that receive their own self-signed Router TLS certificate instead of sharing the common certificate."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for n in var.independent_tls_teams : floor(n) == n && n >= 1 && n <= 15])
    error_message = "independent_tls_teams entries must be integers between 1 and 15."
  }
}

variable "stopped_teams" {
  description = "Team numbers whose VM instances remain stopped (TERMINATED) while preserving disks and IPs."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for n in var.stopped_teams : floor(n) == n && n >= 1 && n <= 15])
    error_message = "stopped_teams entries must be integers between 1 and 15."
  }
}

variable "protected_database_teams" {
  description = "Team numbers whose db1 instance enables GCE deletion_protection."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for n in var.protected_database_teams : floor(n) == n && n >= 1 && n <= 15])
    error_message = "protected_database_teams entries must be integers between 1 and 15."
  }
}

variable "guard_teams" {
  description = "Team numbers where isureal-guard is enabled on app servers."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for n in var.guard_teams : floor(n) == n && n >= 1 && n <= 15])
    error_message = "guard_teams entries must be integers between 1 and 15."
  }
}

variable "guard_stopped_teams" {
  description = "Team numbers where isureal-guard is explicitly kept disabled on app servers (overrides guard_teams)."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for n in var.guard_stopped_teams : floor(n) == n && n >= 1 && n <= 15])
    error_message = "guard_stopped_teams entries must be integers between 1 and 15."
  }
}

variable "early_jpeg_teams" {
  description = "Team numbers where the experimental early JPEG rejection patch is applied on app servers."
  type        = list(number)
  default     = []

  validation {
    condition     = alltrue([for n in var.early_jpeg_teams : floor(n) == n && n >= 1 && n <= 15])
    error_message = "early_jpeg_teams entries must be integers between 1 and 15."
  }
}

variable "portal_team_ids" {
  description = "Map of team number string (\"1\"..\"15\") to positive Portal team ID; enables contestant labels and /etc/isucon/envcheck.json."
  type        = map(number)
  default     = {}

  validation {
    condition     = alltrue([for _, id in var.portal_team_ids : floor(id) == id && id > 0])
    error_message = "portal_team_ids values must be positive integers."
  }
}

variable "team_ssh_public_keys" {
  description = "Map of team number string to SSH public keys installed for the isucon user on app/db servers."
  type        = map(list(string))
  default     = {}
}

variable "team_admin_ssh_public_keys" {
  description = "Map of team number string to operator SSH public keys installed for the isuadmin user on servers and Router."
  type        = map(list(string))
  default     = {}
}

variable "service_image" {
  description = "Explicit GCE image name or self-link for problem servers. When empty, uses the latest image in family isucon2026-problem-server."
  type        = string
  default     = ""
}

variable "router_image" {
  description = "Explicit GCE image name or self-link for Router. When empty, uses the latest image in family isucon2026-router."
  type        = string
  default     = ""
}

variable "team_images" {
  description = "Per-team image overrides keyed by team number string so new teams can be pinned independently."
  type = map(object({
    service_image = string
    router_image  = string
  }))
  default = {}
}

variable "service_machine_type" {
  description = "Default GCE machine type for overseas app servers (app2, app3)."
  type        = string
  default     = "c4-highcpu-2"
}

variable "asia_machine_type" {
  description = "Default GCE machine type for the Asia app server (app1)."
  type        = string
  default     = "n1-custom-2-4096"
}

variable "database_machine_type" {
  description = "Default GCE machine type for the database server (db1)."
  type        = string
  default     = "n1-custom-2-4096"
}

variable "router_machine_type" {
  description = "Default GCE machine type for the Router VM."
  type        = string
  default     = "c4-highcpu-4"
}

variable "service_min_cpu_platform" {
  description = "Minimum CPU platform for overseas app servers (app2, app3). Empty leaves GCE default."
  type        = string
  default     = ""
}

variable "asia_min_cpu_platform" {
  description = "Minimum CPU platform for the Asia app server (app1). Intel Skylake pins N1 to Skylake (no SHA-NI)."
  type        = string
  default     = "Intel Skylake"
}

variable "database_min_cpu_platform" {
  description = "Minimum CPU platform for the database server (db1). Intel Skylake pins N1 to Skylake (no SHA-NI)."
  type        = string
  default     = "Intel Skylake"
}

variable "router_min_cpu_platform" {
  description = "Minimum CPU platform for the Router VM. Empty leaves GCE default."
  type        = string
  default     = ""
}

variable "team_router_machine_types" {
  description = "Per-team Router machine type overrides keyed by team number string."
  type        = map(string)
  default     = {}
}

variable "team_server_machine_types" {
  description = "Per-team per-server machine type overrides (e.g. {\"7\" = { app2 = \"c4-highcpu-4\" }})."
  type        = map(map(string))
  default     = {}

  validation {
    condition = alltrue(flatten([
      for _, servers in var.team_server_machine_types : [
        for id, _ in servers : contains(["app1", "app2", "app3", "db1"], id)
      ]
    ]))
    error_message = "team_server_machine_types server keys must be one of app1, app2, app3, db1."
  }
}

variable "disk_type" {
  description = "Optional global boot disk type override for all contest VMs. Leave empty to use per-role disk type defaults."
  type        = string
  default     = ""
}

variable "service_disk_type" {
  description = "Boot disk type for overseas app servers (app2, app3)."
  type        = string
  default     = "hyperdisk-balanced"
}

variable "asia_disk_type" {
  description = "Boot disk type for the Asia app server (app1). pd-ssd is required for self-serve N1 VMs."
  type        = string
  default     = "pd-ssd"
}

variable "database_disk_type" {
  description = "Boot disk type for the database server (db1). pd-ssd is required for self-serve N1 VMs."
  type        = string
  default     = "pd-ssd"
}

variable "router_disk_type" {
  description = "Boot disk type for the Router VM."
  type        = string
  default     = "hyperdisk-balanced"
}

variable "service_disk_size_gb" {
  description = "Boot disk size in GB for app servers (app1..3)."
  type        = number
  default     = 60
}

variable "database_disk_size_gb" {
  description = "Boot disk size in GB for the database server (db1). 200 GB on pd-ssd yields 6,000 IOPS."
  type        = number
  default     = 200
}

variable "router_disk_size_gb" {
  description = "Boot disk size in GB for the Router VM."
  type        = number
  default     = 20
}

variable "database_disk_iops" {
  description = "Provisioned IOPS for db1 when using a Hyperdisk disk type."
  type        = number
  default     = 6000
}

variable "database_disk_throughput" {
  description = "Provisioned throughput in MiB/s for db1 when using a Hyperdisk disk type."
  type        = number
  default     = 200
}

variable "client_cidrs" {
  description = "Allowed source CIDR ranges for Router ports 443 and 8080 (benchmarker / supervisor egress IPs)."
  type        = list(string)
  default     = []
}

variable "ssh_cidrs" {
  description = "Optional temporary direct SSH source CIDRs for problem servers (excluding Router). Leave empty to use Cloud IAP only; never include 0.0.0.0/0 or server external IP ranges (which would let servers tunnel past Router tc shaping)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for cidr in var.ssh_cidrs : trimspace(cidr) != "0.0.0.0/0"])
    error_message = "ssh_cidrs must not contain 0.0.0.0/0 because allowing arbitrary external SSH lets servers tunnel to peer servers' external IPs and bypass Router tc shaping."
  }
}

variable "enable_instance_compute_viewer" {
  description = "Grant roles/compute.viewer to the shared contest VM service account. Leave false in multi-team projects so contestants cannot read other teams' VM user-data metadata; enable only for isolated single-team projects running on-VM envcheck."
  type        = bool
  default     = false
}

variable "tls_certificate" {
  description = "Optional external PEM certificate chain for Router HTTPS. When empty, a self-signed certificate is generated."
  type        = string
  default     = ""
  sensitive   = true
}

variable "tls_private_key" {
  description = "Optional external PEM private key for Router HTTPS. Must be set together with tls_certificate."
  type        = string
  default     = ""
  sensitive   = true
}
