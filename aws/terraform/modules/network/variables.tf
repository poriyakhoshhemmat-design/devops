variable "name" {
  description = "Prefix for every resource name in this module."
  type        = string
}

variable "region" {
  description = "Region, used to build the endpoint service names (com.amazonaws.<region>.<service>)."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block."
  type        = string
}

variable "availability_zones" {
  description = "AZs, one entry per subnet in each tier."
  type        = list(string)

  validation {
    condition     = length(var.availability_zones) >= 2
    error_message = "Two AZs minimum: one AZ is a single point of failure, not a design."
  }
}

variable "public_subnets" {
  description = "Public CIDRs, one per AZ, in AZ order. Must be the same length as availability_zones."
  type        = list(string)
}

variable "private_subnets" {
  description = "Private/workload CIDRs, one per AZ."
  type        = list(string)
}

variable "data_subnets" {
  description = "Data CIDRs, one per AZ. These get no default route."
  type        = list(string)
}

variable "nat_per_az" {
  description = "One NAT gateway per AZ (true) or a single shared NAT (false)."
  type        = bool
  default     = true
}

variable "gateway_endpoints" {
  description = "Gateway VPC endpoints, which are free. s3 and dynamodb are the ones that matter."
  type        = list(string)
  default     = ["s3", "dynamodb"]
}

variable "interface_endpoints" {
  description = "Interface endpoints (~$0.01/hour per AZ each). Empty is a valid choice: traffic then goes through NAT."
  type        = list(string)
  default     = []
}

variable "enable_flow_logs" {
  description = "Rejected-traffic flow logs to CloudWatch. Off means no forensic record of blocked connections."
  type        = bool
  default     = true
}

variable "flow_log_retention_days" {
  description = "CloudWatch Logs retention for flow logs."
  type        = number
  default     = 30
}

variable "tags" {
  description = "Additional tags merged onto every resource."
  type        = map(string)
  default     = {}
}
