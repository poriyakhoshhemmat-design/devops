# VPC, subnets, Cloud NAT and Private Google Access.
#
# GCP differs from AWS in one structural way that this module encodes: a VPC is GLOBAL. A
# subnet is regional, and any VM in the VPC can reach any subnet without peering. That makes
# the aws/ module's "three tiers" pattern simpler here (no route tables, no per-AZ NAT) and
# introduces a different trap: cross-region traffic inside the same VPC is billed as egress.

terraform {
  required_version = ">= 1.8.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
}

variable "project" {
  description = "Project id the network lives in (the host project when shared VPC is used)."
  type        = string
}

variable "name" {
  description = "Network name."
  type        = string
}

variable "region" {
  description = "Primary region for the regional subnets and the Cloud Router."
  type        = string
}

variable "subnets" {
  description = "Subnets to create: name, region, CIDR, and whether private (Cloud NAT + Private Google Access)."
  type = list(object({
    name    = string
    region  = string
    cidr    = string
    private = bool
    # GCP-specific: pods and services need their own ranges on a GKE subnet. Without
    # secondary ranges a GKE cluster has to use a node CIDR for pods, and runs out.
    secondary_pods     = optional(string)
    secondary_services = optional(string)
  }))
}

variable "nat_ip_count" {
  description = "Static IPs for Cloud NAT. Two per NAT gives HA and a predictable egress allowlist; zero means auto-allocated."
  type        = number
  default     = 2
}

variable "enable_private_google_access" {
  description = "Private Google Access: reach Google APIs (GCS, BigQuery, Artifact Registry) from a private subnet with no external IP and no NAT. Free, and the single most effective egress saving."
  type        = bool
  default     = true
}

variable "enable_flow_logs" {
  description = "VPC flow logs. Sampling 100% doubles network cost on the logged subnets; 10% is the usual forensic compromise."
  type        = bool
  default     = true
}

variable "flow_log_sampling" {
  type    = number
  default = 0.1
}

resource "google_compute_network" "this" {
  name                    = var.name
  project                 = var.project
  auto_create_subnetworks = false
  routing_mode            = "GLOBAL"

  # GCP's default MTU is 1460; 1500 matches most on-prem links and avoids fragmentation on
  # Interconnect. Changing it later requires a VM restart, so decide at creation.
  mtu = 1500
}

resource "google_compute_subnetwork" "this" {
  for_each = { for s in var.subnets : s.name => s }

  name          = each.value.name
  project       = var.project
  region        = each.value.region
  network       = google_compute_network.this.id
  ip_cidr_range = each.value.cidr

  # Without this, a VM with no external IP cannot reach gcs.googleapis.com or the metadata
  # server's Google endpoints, and "no internet" becomes "no Google APIs" - which breaks
  # image pulls and logging in ways that look like a broken cluster.
  private_ip_google_access = var.enable_private_google_access

  dynamic "secondary_ip_range" {
    for_each = each.value.secondary_pods == null ? [] : [each.value.secondary_pods]
    content {
      range_name    = "pods"
      ip_cidr_range = secondary_ip_range.value
    }
  }

  dynamic "secondary_ip_range" {
    for_each = each.value.secondary_services == null ? [] : [each.value.secondary_services]
    content {
      range_name    = "services"
      ip_cidr_range = secondary_ip_range.value
    }
  }

  dynamic "log_config" {
    for_each = var.enable_flow_logs ? [1] : []
    content {
      aggregation_interval = "INTERVAL_5_SEC"
      flow_sampling        = var.flow_log_sampling
      metadata             = "INCLUDE_ALL_METADATA"
    }
  }
}

# --- Cloud NAT -------------------------------------------------------------------
# GCP has no NAT gateway resource: NAT is a property of a Cloud Router and applies to the
# subnets you list. The consequence is that egress IPs are *nat_ips*, and that any service
# requiring an allowlist needs these addresses, which change if the NAT is recreated.
resource "google_compute_router" "this" {
  name    = "${var.name}-router"
  project = var.project
  region  = var.region
  network = google_compute_network.this.id
}

resource "google_compute_address" "nat" {
  count = var.nat_ip_count

  name         = "${var.name}-nat-${count.index}"
  project      = var.project
  region       = var.region
  address_type = "EXTERNAL"
  network_tier = "PREMIUM"
}

resource "google_compute_router_nat" "this" {
  name    = "${var.name}-nat"
  project = var.project
  region  = var.region
  router  = google_compute_router.this.name

  nat_ip_allocate_option = var.nat_ip_count > 0 ? "MANUAL_ONLY" : "AUTO_ONLY"
  nat_ips                = google_compute_address.nat[*].self_link

  # Only the private subnets get NAT. A public subnet with a NAT is a public subnet with
  # two ways out, which is how egress becomes unexplainable.
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  dynamic "subnetwork" {
    for_each = [for s in var.subnets : s if s.private]
    content {
      name                    = google_compute_subnetwork.this[subnetwork.value.name].id
      source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
    }
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# --- firewall --------------------------------------------------------------------
# GCP's implied rules allow egress to 0.0.0.0/0 and deny ingress; the only thing that makes
# a VPC private is the absence of an external IP, not the absence of a firewall rule. These
# two rules make the intent explicit and give the flow logs something to show.
resource "google_compute_firewall" "deny_all_ingress" {
  name      = "${var.name}-deny-all-ingress"
  project   = var.project
  network   = google_compute_network.this.id
  direction = "INGRESS"
  priority  = 65534

  deny {
    protocol = "all"
  }

  source_ranges = ["0.0.0.0/0"]
}

resource "google_compute_firewall" "allow_internal" {
  name      = "${var.name}-allow-internal"
  project   = var.project
  network   = google_compute_network.this.id
  direction = "INGRESS"
  priority  = 1000

  allow {
    protocol = "tcp"
  }
  allow {
    protocol = "udp"
  }
  allow {
    protocol = "icmp"
  }

  # East-west inside the VPC only. A rule with 0.0.0.0/0 here is the most common GCP
  # mistake, and it is usually written to "make it work" during a debugging session.
  source_ranges = [for s in var.subnets : s.cidr]
}
