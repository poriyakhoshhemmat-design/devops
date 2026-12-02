output "network_id" {
  value = google_compute_network.this.id
}

output "network_name" {
  value = google_compute_network.this.name
}

output "subnet_names" {
  value = { for k, s in google_compute_subnetwork.this : k => s.name }
}

output "nat_ips" {
  description = "Reserved egress addresses, in allocation order."
  value       = google_compute_address.nat[*].address
}

output "router" {
  value = google_compute_router.this.name
}
