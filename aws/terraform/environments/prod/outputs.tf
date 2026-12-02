output "vpc_id" {
  description = "VPC id — the input every downstream stack (EKS, RDS, ALB) needs."
  value       = module.network.vpc_id
}

output "vpc_cidr" {
  description = "The VPC CIDR, so a peering or VPN proposal can be checked for overlap without reading the console."
  value       = var.vpc_cidr
}

output "private_subnet_ids" {
  description = "Workload subnets, one per AZ. EKS node groups and internal ALBs go here."
  value       = module.network.private_subnet_ids
}

output "data_subnet_ids" {
  description = "Data subnets: no internet route at all. RDS/ElastiCache only."
  value       = module.network.data_subnet_ids
}

output "nat_gateway_ips" {
  description = "Egress IPs. Anything that allowlists you — a partner API, a database firewall — needs these, and they change if a NAT is replaced."
  value       = module.network.nat_gateway_ips
}

output "endpoint_ids" {
  description = "VPC endpoint ids, so an audit can prove traffic to S3/ECR never leaves the VPC."
  value       = module.network.endpoint_ids
}

output "dr_kms_key_arn" {
  description = "The replica key in dr_region. A backup restore in DR needs this ARN, not the primary one."
  value       = try(aws_kms_replica_key.backups_dr.arn, null)
}
