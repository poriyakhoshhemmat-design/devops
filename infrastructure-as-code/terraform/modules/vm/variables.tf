variable "name" {
  description = "VM name, must match the inventory hostname"
  type        = string
}

variable "node_name" {
  description = "Proxmox node that hosts the VM"
  type        = string
}

variable "vm_id" {
  description = "Explicit VM ID keeps the inventory stable across rebuilds"
  type        = number
}

variable "tags" {
  description = "Proxmox tags"
  type        = list(string)
  default     = ["lab", "opentofu"]
}

variable "template_vm_id" {
  description = "VM ID of the cloud-init template to clone"
  type        = number
}

variable "template_node_name" {
  description = "Node holding the template (leave empty when it is local)"
  type        = string
  default     = null
}

variable "cores" {
  description = "vCPU count"
  type        = number
  default     = 2
}

variable "memory_mb" {
  description = "Dedicated RAM in MiB"
  type        = number
  default     = 4096
}

variable "cpu_type" {
  description = "CPU model exposed to the guest; x86-64-v2-AES needs live migration support"
  type        = string
  default     = "x86-64-v2-AES"
}

variable "disk_gb" {
  description = "Root disk size in GiB"
  type        = number
  default     = 40
}

variable "datastore_id" {
  description = "Storage for the disk and cloud-init drive"
  type        = string
  default     = "local-lvm"
}

variable "bridge" {
  description = "Linux bridge for the VM NIC"
  type        = string
  default     = "vmbr0"
}

variable "vlan_id" {
  description = "VLAN tag (null for untagged)"
  type        = number
  default     = null
}

variable "mtu" {
  description = "NIC MTU; 1450 for links with encapsulated overlays"
  type        = number
  default     = 1500
}

variable "ip_address" {
  description = "Static IPv4 in CIDR form, e.g. 10.10.10.11/24"
  type        = string
}

variable "gateway" {
  description = "Default gateway for the subnet"
  type        = string
}

variable "domain" {
  description = "Search domain"
  type        = string
  default     = "lab.internal"
}

variable "dns_servers" {
  description = "Resolver list"
  type        = list(string)
  default     = ["1.1.1.1", "9.9.9.9"]
}

variable "cloud_init_user" {
  description = "User cloud-init creates; must exist in the SSH allow group"
  type        = string
  default     = "ops"
}

variable "ssh_public_keys" {
  description = "Authorised keys for the cloud-init user"
  type        = list(string)
}

variable "cloud_init_user_data_file_id" {
  description = "Optional custom user-data file ID from Proxmox storage"
  type        = string
  default     = null
}
