variable "project_name" {
  description = "Project identifier for resource naming and tagging"
  type        = string
  default     = "paysecure"
}

variable "environment" {
  description = "Deployment environment (production, staging)"
  type        = string
  default     = "production"

  validation {
    condition     = contains(["production", "staging"], var.environment)
    error_message = "Environment must be production or staging."
  }
}

variable "primary_region" {
  description = "Primary Indian AWS region (Mumbai)"
  type        = string
  default     = "ap-south-1"
}

variable "dr_region" {
  description = "Secondary DR Indian AWS region (Hyderabad)"
  type        = string
  default     = "ap-south-2"
}

variable "dr_tier" {
  description = "Configured DR tier (hot-standby, warm-standby, active-active)"
  type        = string
  default     = "hot-standby"
}

variable "domain_name" {
  description = "Primary payment API domain name"
  type        = string
  default     = "paysecure.in"
}

variable "eks_version" {
  description = "Supported Amazon EKS Kubernetes version for Q3 2026 (fixes EOL 1.28 from brief)"
  type        = string
  default     = "1.31"
}

variable "db_master_username" {
  description = "Aurora PostgreSQL master username"
  type        = string
  default     = "paysecure_admin"
  sensitive   = true
}

variable "db_master_password" {
  description = "Aurora PostgreSQL master password (injected via CI/Secrets Manager)"
  type        = string
  sensitive   = true
}
