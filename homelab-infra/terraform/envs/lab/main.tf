terraform {
  required_version = ">= 1.6.0"

  required_providers {
    proxmox = {
      source  = "bpg/proxmox"
      version = "~> 0.60"
    }
  }

  # Remote state, so the lab is not tied to one workstation's disk.
  # Create the bucket/container first; keep credentials in the environment
  # (AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY or the S3 backend equivalents).
  # backend "s3" {
  #   bucket                      = "lab-tfstate"
  #   key                         = "homelab/terraform.tfstate"
  #   region                      = "us-east-1"
  #   endpoints                   = { s3 = "https://s3.example.com" }
  #   skip_credentials_validation = true
  #   skip_region_validation      = true
  # }
}

provider "proxmox" {
  # Or export PROXMOX_VE_ENDPOINT / PROXMOX_VE_API_TOKEN and remove these lines.
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
  ssh {
    agent    = true
    username = "root"
  }
}

locals {
  # Single source of truth for the lab: the map below becomes both the VMs and
  # the Ansible inventory inputs. IDs are explicit so a rebuild keeps identity.
  nodes = {
    cp1     = { vm_id = 111, ip = "10.10.10.11/24", cores = 2, memory_mb = 4096, disk_gb = 40, tags = ["k8s", "control-plane"] }
    cp2     = { vm_id = 112, ip = "10.10.10.12/24", cores = 2, memory_mb = 4096, disk_gb = 40, tags = ["k8s", "control-plane"] }
    cp3     = { vm_id = 113, ip = "10.10.10.13/24", cores = 2, memory_mb = 4096, disk_gb = 40, tags = ["k8s", "control-plane"] }
    worker1 = { vm_id = 121, ip = "10.10.10.21/24", cores = 4, memory_mb = 8192, disk_gb = 80, tags = ["k8s", "worker"] }
    worker2 = { vm_id = 122, ip = "10.10.10.22/24", cores = 4, memory_mb = 8192, disk_gb = 80, tags = ["k8s", "worker"] }
    worker3 = { vm_id = 123, ip = "10.10.10.23/24", cores = 4, memory_mb = 8192, disk_gb = 80, tags = ["k8s", "worker"] }
    swarm1  = { vm_id = 131, ip = "10.10.10.31/24", cores = 2, memory_mb = 4096, disk_gb = 40, tags = ["swarm", "manager"] }
    swarm2  = { vm_id = 132, ip = "10.10.10.32/24", cores = 2, memory_mb = 4096, disk_gb = 40, tags = ["swarm", "manager"] }
    swarm3  = { vm_id = 133, ip = "10.10.10.33/24", cores = 2, memory_mb = 2048, disk_gb = 40, tags = ["swarm", "worker"] }
    obs1    = { vm_id = 141, ip = "10.10.10.41/24", cores = 4, memory_mb = 8192, disk_gb = 120, tags = ["monitoring"] }
  }
}

module "vm" {
  source   = "../../modules/vm"
  for_each = local.nodes

  name       = each.key
  node_name  = var.proxmox_node
  vm_id      = each.value.vm_id
  ip_address = each.value.ip
  gateway    = var.lab_gateway
  cores      = each.value.cores
  memory_mb  = each.value.memory_mb
  disk_gb    = each.value.disk_gb
  tags       = concat(["lab"], each.value.tags)

  template_vm_id     = var.template_vm_id
  template_node_name = var.proxmox_node
  datastore_id       = var.datastore_id
  bridge             = var.bridge
  vlan_id            = var.vlan_id

  ssh_public_keys = [var.ssh_public_key]
  domain          = var.lab_domain
}
