output "network_id" {
  description = "The VPC self link — input to GKE, Cloud SQL private IP, and every other stack."
  value       = module.network.network_id
}

output "subnet_names" {
  description = "Subnet names by region, for GKE's `subnetwork` field."
  value       = module.network.subnet_names
}

output "nat_ips" {
  description = "Static egress IPs. Anything that allowlists you needs these, and they are stable only because they are reserved addresses."
  value       = module.network.nat_ips
}

output "pods_range" {
  description = "Secondary range GKE uses for pods. Its size is the maximum number of pods in the cluster — /16 ≈ 65k."
  value       = "10.31.0.0/16"
}
