variable "proxmox_endpoint" {
  description = "Proxmox API endpoint, e.g. https://pve.lab.internal:8006/"
  type        = string
  default     = "https://pve.lab.internal:8006/"
}

variable "proxmox_api_token" {
  description = "API token in the form user@realm!tokenid=secret"
  type        = string
  sensitive   = true
}

variable "proxmox_insecure" {
  description = "Skip TLS verification (only for a self-signed lab CA)"
  type        = bool
  default     = false
}

variable "proxmox_node" {
  description = "Proxmox node name"
  type        = string
  default     = "pve"
}

variable "template_vm_id" {
  description = "VM ID of the cloud-init template"
  type        = number
  default     = 9000
}

variable "datastore_id" {
  description = "Storage for VM disks"
  type        = string
  default     = "local-lvm"
}

variable "bridge" {
  description = "Network bridge"
  type        = string
  default     = "vmbr0"
}

variable "vlan_id" {
  description = "VLAN tag for lab machines (null = untagged)"
  type        = number
  default     = 10
}

variable "lab_gateway" {
  description = "Default gateway for 10.10.10.0/24"
  type        = string
  default     = "10.10.10.1"
}

variable "lab_domain" {
  description = "Internal DNS domain"
  type        = string
  default     = "lab.internal"
}

variable "ssh_public_key" {
  description = "Public key injected into every VM by cloud-init"
  type        = string
  sensitive   = false
}
