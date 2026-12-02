# The production composition: a VPC, its endpoints, and the identifiers everything else
# needs. Deliberately small — this is the network substrate, not an application platform.
#
# What is NOT in this stack, on purpose:
#   * EKS clusters (docs/03-eks.md argues for a separate state file: a cluster upgrade
#     should not be able to touch the VPC that everything else depends on)
#   * RDS/ElastiCache (per-service state, so a database change cannot roll the network)
#   * IAM roles for workloads (per-team, created next to the team, not in a shared stack)
#
# The rule behind that split: a state file is a blast radius. One large stack means every
# `apply` has the privileges of everything in it.

locals {
  # 10.0.0.0/16 split into three tiers × N AZs. cidrsubnet arithmetic is used rather than
  # hard-coded strings so that changing az_count never produces a silent overlap.
  az_count = length(var.availability_zones)

  # Public: /24 each (254 usable, AWS reserves 5 per subnet).
  public_subnets = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 8, i)]
  # Private (workloads): the next block of /24s.
  private_subnets = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 8, i + 8)]
  # Data (RDS/ElastiCache): no route to the internet at all, reached only from private.
  data_subnets = [for i in range(local.az_count) : cidrsubnet(var.vpc_cidr, 8, i + 16)]
}

module "network" {
  source = "../../modules/network"

  name     = "${var.project}-${var.environment}"
  region   = var.region
  vpc_cidr = var.vpc_cidr

  availability_zones = var.availability_zones
  public_subnets     = local.public_subnets
  private_subnets    = local.private_subnets
  data_subnets       = local.data_subnets

  # One NAT per AZ. The alternative (a single NAT shared by all AZs) is ~2/3 cheaper and
  # turns an AZ failure into an egress outage for the whole VPC — see docs/06-cost.md,
  # which is explicit about when the cheap option is the right one (lab, not production).
  nat_per_az = var.nat_per_az

  # Gateway endpoints are free; interface endpoints are ~$0.01/hour per AZ each. Both are
  # listed here so the bill is a decision rather than a surprise.
  gateway_endpoints   = ["s3", "dynamodb"]
  interface_endpoints = var.interface_endpoints

  enable_flow_logs        = true
  flow_log_retention_days = var.flow_log_retention_days

  tags = {
    Owner      = var.owner
    CostCenter = var.cost_center
  }
}

# A variable validation can only reference its own variable, so a rule that spans two
# variables belongs in a `check` block. This runs on every plan/apply and says what is
# wrong instead of letting a "replica" key be created in the same region as its primary.
check "dr_region_differs" {
  assert {
    condition     = var.dr_region != var.region
    error_message = "dr_region must differ from region, or the 'replica' key is the same key and there is no disaster recovery."
  }
}

# Cross-region replication of the KMS key used for backups. A backup encrypted with a
# regional key cannot be restored in another region — which is discovered during the
# disaster recovery test, not before it.
resource "aws_kms_replica_key" "backups_dr" {
  provider = aws.dr

  description             = "${var.project} ${var.environment} backup key (DR replica)"
  primary_key_arn         = var.backup_kms_key_arn
  deletion_window_in_days = 30
  enabled                 = true
}
