variable "project_id" {
  description = "Project id (not the display name). Globally unique and immutable - plan it."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be 6-30 chars, lowercase letters/digits/hyphens, and cannot end with a hyphen."
  }
}

variable "project_name" {
  description = "Short name used for resource names inside the project."
  type        = string
}

variable "environment" {
  type    = string
  default = "prod"

  validation {
    condition     = contains(["prod", "staging", "dev"], var.environment)
    error_message = "environment must be prod, staging or dev - it is a label and a name prefix."
  }
}

variable "region" {
  description = "Primary region."
  type        = string
  default     = "europe-west1"
}

variable "dr_region" {
  description = "DR region. Must differ from region; asserted in a check block below."
  type        = string
  default     = "europe-west4"
}

variable "owner" {
  description = "Team label. Cost export groups by it."
  type        = string
}

variable "billing_account" {
  description = "Billing account id, for the budget. Empty disables the budget resource."
  type        = string
  default     = ""
}

variable "monthly_budget_eur" {
  description = "Monthly budget in EUR. The 80%/100%/150% thresholds alert; they do not stop anything (a hard stop needs a budget action)."
  type        = number
  default     = 500
}

check "dr_region_differs" {
  assert {
    condition     = var.dr_region != var.region
    error_message = "dr_region must differ from region, or the DR subnet is in the same region as production."
  }
}
