variable "region" {
  description = "Primary region. Everything in this stack lands here except the DR replica."
  type        = string
  default     = "eu-central-1"
}

variable "dr_region" {
  description = "Disaster-recovery region. Must differ from `region`; that is asserted in a check block, not here (a variable validation may only reference its own variable)."
  type        = string
  default     = "eu-west-1"
}

variable "project" {
  description = "Short project slug. Used as the resource name prefix and in every tag."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,15}$", var.project))
    error_message = "project must be 3-16 chars, lowercase alphanumeric or hyphen, starting with a letter."
  }
}

variable "environment" {
  description = "prod | staging | dev. Part of every name, so a resource in the wrong account is obvious."
  type        = string
  default     = "prod"

  validation {
    condition     = contains(["prod", "staging", "dev"], var.environment)
    error_message = "environment must be one of: prod, staging, dev."
  }
}

variable "vpc_cidr" {
  description = "VPC CIDR. /16 gives room for three tiers × three AZs with /24s and growth."
  type        = string
  default     = "10.20.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) <= 16
    error_message = "vpc_cidr must be a valid CIDR with a prefix of /16 or larger (fewer addresses)."
  }
}

variable "availability_zones" {
  description = "AZs to spread across. Three is the minimum for a real Multi-AZ design; two gives no headroom during an AZ event."
  type        = list(string)
  default     = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]

  validation {
    condition     = length(var.availability_zones) >= 2
    error_message = "At least two AZs. One AZ is not a network design, it is a single point of failure."
  }
}

variable "nat_per_az" {
  description = "true = one NAT gateway per AZ (~$32/month each). false = a single NAT, cheaper, and an AZ failure becomes an egress outage."
  type        = bool
  default     = true
}

variable "interface_endpoints" {
  description = "Interface endpoints (~$0.01/hour per AZ each). Only the services in the data path: ecr.api, ecr.dkr, logs, sts, kms, secretsmanager."
  type        = list(string)
  default     = ["ecr.api", "ecr.dkr", "logs", "sts", "kms", "secretsmanager"]
}

variable "flow_log_retention_days" {
  description = "VPC flow log retention. 30 days is the usual compromise between forensic need and CloudWatch Logs cost (~$0.03/GB stored)."
  type        = number
  default     = 30
}

variable "backup_kms_key_arn" {
  description = "ARN of the regional backup key that gets replicated to dr_region. Empty disables the replica."
  type        = string
  default     = ""
}

variable "owner" {
  description = "Team or person accountable for this stack. A tag, but also the answer to 'who do I page'."
  type        = string
}

variable "cost_center" {
  description = "Value used by the cost allocation report. Without it, spend cannot be attributed."
  type        = string
  default     = "platform"
}
