variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "project_name" {
  type    = string
  default = "rds-zero-downtime-dr"
}

variable "my_ip_cidr" {
  description = "Public IPv4 address allowed to SSH to the source, in /32 CIDR notation."
  type        = string

  validation {
    condition     = can(cidrnetmask(var.my_ip_cidr)) && endswith(var.my_ip_cidr, "/32")
    error_message = "my_ip_cidr must be a valid IPv4 /32 CIDR."
  }
}

variable "ssh_public_key" {
  type      = string
  sensitive = true
}

variable "db_name" {
  type    = string
  default = "erp_prod"

  validation {
    condition     = can(regex("^[A-Za-z][A-Za-z0-9_]{0,62}$", var.db_name))
    error_message = "db_name must start with a letter and contain at most 63 letters, digits, or underscores."
  }
}

variable "enable_read_replica" {
  description = "Create the same-region read replica. Disable to use an RDS-managed master password."
  type        = bool
  default     = true
}
