# Production composition: one host project, three regional subnets, Cloud NAT in the primary
# region, and the project-level services the workloads need.
#
# Deliberately does NOT create: GKE, Cloud SQL, buckets with data. Each is its own state file,
# for the same reason as in aws/: a state file is a blast radius, and a cluster upgrade must
# not be able to touch the network everything depends on.

terraform {
  required_version = ">= 1.8.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }

  # State in GCS. The bucket must exist and have versioning on; `tofu init` with
  # -backend-config supplies it so no project id is committed.
  backend "gcs" {
    # bucket = "acme-tfstate"
    # prefix = "gcp/prod"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region

  # Every resource gets these labels, and GCP billing export groups by label. Without
  # default_labels the cost report has an "unlabelled" bar that grows every month.
  default_labels = {
    environment = var.environment
    managed_by  = "opentofu"
    repository  = "devops-gcp"
    owner       = var.owner
  }
}

# The API must be enabled before a resource can be created; the factory handles it, and this
# data source makes the dependency explicit instead of leaving it to retry loops.
data "google_project" "this" {
  project_id = var.project_id
}

locals {
  # Regional subnets in three regions: the primary, a DR region, and a second EU region for
  # latency-sensitive neighbours. GKE needs secondary ranges for pods and services.
  subnets = [
    {
      name               = "prod-eu-west1-nodes"
      region             = var.region
      cidr               = "10.30.0.0/20"
      private            = true
      secondary_pods     = "10.31.0.0/16"
      secondary_services = "10.32.0.0/20"
    },
    {
      name               = "prod-eu-west1-data"
      region             = var.region
      cidr               = "10.33.0.0/24"
      private            = true
      secondary_pods     = null
      secondary_services = null
    },
    {
      name               = "prod-${var.dr_region}-nodes"
      region             = var.dr_region
      cidr               = "10.34.0.0/20"
      private            = true
      secondary_pods     = "10.35.0.0/16"
      secondary_services = "10.36.0.0/20"
    },
  ]
}

module "network" {
  source = "../../modules/network"

  project = var.project_id
  name    = "${var.project_name}-${var.environment}"
  region  = var.region

  subnets = local.subnets

  # Two static NAT IPs: HA for the NAT itself, and a stable egress allowlist for partners.
  # Zero would auto-allocate and the allowlist would change on every NAT rebuild.
  nat_ip_count = 2

  # Free, and it keeps Google API traffic (GCS, Artifact Registry, logging) off the NAT.
  enable_private_google_access = true

  # 10% sampling: 100% doubles the network cost on the logged subnets.
  enable_flow_logs  = true
  flow_log_sampling = 0.1
}

# A budget per project, because "no budget" is how a runaway job becomes a conversation with
# finance. The alert is the point; the hard cap is a second budget with a 100% threshold.
resource "google_billing_budget" "this" {
  count = var.billing_account == "" ? 0 : 1

  billing_account = var.billing_account
  display_name    = "${var.project_name}-${var.environment}"

  budget_filter {
    projects = ["projects/${var.project_id}"]
  }

  amount {
    specified_amount {
      currency_code = "EUR"
      units         = tostring(var.monthly_budget_eur)
    }
  }

  threshold_rules {
    threshold_percent = 0.8
  }
  threshold_rules {
    threshold_percent = 1.0
  }
  threshold_rules {
    threshold_percent = 1.5
  }
}
