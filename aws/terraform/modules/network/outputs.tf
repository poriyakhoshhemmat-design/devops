output "vpc_id" {
  value = aws_vpc.this.id
}

output "public_subnet_ids" {
  value = [for k in var.availability_zones : aws_subnet.public[k].id]
}

output "private_subnet_ids" {
  value = [for k in var.availability_zones : aws_subnet.private[k].id]
}

output "data_subnet_ids" {
  value = [for k in var.availability_zones : aws_subnet.data[k].id]
}

output "nat_gateway_ips" {
  description = "Public egress addresses, in AZ order. Allowlist these where a partner requires an IP."
  value       = [for k in tolist(local.nat_azs) : aws_eip.nat[k].public_ip]
}

output "endpoint_ids" {
  description = "Gateway and interface endpoint ids — the evidence that S3/ECR traffic stays inside the VPC."
  value = merge(
    { for k, v in aws_vpc_endpoint.gateway : k => v.id },
    { for k, v in aws_vpc_endpoint.interface : k => v.id },
  )
}

output "route_table_ids" {
  value = {
    public  = aws_route_table.public.id
    private = { for k, v in aws_route_table.private : k => v.id }
    data    = aws_route_table.data.id
  }
}
