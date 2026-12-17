variable "project_id" {
  type        = string
  default     = ""
  description = "GCP project ID for building and storing Compute Engine images (pass -var project_id=... or set PKR_VAR_project_id)."

  validation {
    condition     = trimspace(var.project_id) != ""
    error_message = "The project_id variable must be non-empty (pass -var project_id=... or set PKR_VAR_project_id)."
  }
}

variable "zone" {
  type        = string
  default     = "asia-northeast1-a"
  description = "GCP zone for the temporary build instance."
}

variable "network" {
  type        = string
  default     = "default"
  description = "VPC network for the temporary build instance."
}

variable "subnetwork" {
  type        = string
  default     = ""
  description = "VPC subnetwork for the temporary build instance. Optional when using the default auto-mode VPC."
}

variable "use_iap" {
  type        = bool
  default     = true
  description = "Tunnel SSH through Cloud Identity-Aware Proxy (IAP)."
}

variable "omit_external_ip" {
  type        = bool
  default     = false
  description = "Omit an external IP on the temporary build instance (requires use_iap = true and Cloud NAT or Private Google Access for outbound internet)."
}

variable "problem_server_build_machine_type" {
  type        = string
  default     = "c4-highcpu-8"
  description = "GCE machine type for building the problem-server image."
}

variable "router_build_machine_type" {
  type        = string
  default     = "c4-highcpu-4"
  description = "GCE machine type for building the router image."
}

variable "disk_type" {
  type        = string
  default     = "hyperdisk-balanced"
  description = "GCE boot disk type for the temporary build instances."
}
