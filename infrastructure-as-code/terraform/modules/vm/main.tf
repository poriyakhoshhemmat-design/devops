# One VM, cloned from a cloud-init-ready template.
#
# The template is built once outside this module (Debian/Ubuntu cloud image with
# qemu-guest-agent and cloud-init installed). Everything after that is data:
# no manual clicking, no per-host drift.
resource "proxmox_virtual_environment_vm" "this" {
  name        = var.name
  description = "Managed by OpenTofu (infrastructure-as-code). Changes will be reverted."
  node_name   = var.node_name
  vm_id       = var.vm_id
  tags        = var.tags

  started = true
  on_boot = true
  bios    = "ovmf"

  agent {
    enabled = true
    type    = "virtio"
    trim    = true
  }

  clone {
    vm_id     = var.template_vm_id
    node_name = var.template_node_name
    full      = true
  }

  cpu {
    cores = var.cores
    type  = var.cpu_type
    units = 100
  }

  memory {
    dedicated = var.memory_mb
    floating  = 0
  }

  disk {
    datastore_id = var.datastore_id
    interface    = "scsi0"
    size         = var.disk_gb
    file_format  = "raw"
    iothread     = true
    discard      = "on"
    ssd          = true
  }

  network_device {
    bridge   = var.bridge
    model    = "virtio"
    vlan_id  = var.vlan_id
    firewall = true
    mtu      = var.mtu
  }

  initialization {
    datastore_id = var.datastore_id

    ip_config {
      ipv4 {
        address = var.ip_address
        gateway = var.gateway
      }
    }

    dns {
      domain  = var.domain
      servers = var.dns_servers
    }

    user_account {
      username = var.cloud_init_user
      keys     = var.ssh_public_keys
      # Never bake a password: keys only, the image disables password auth.
      password = null
    }

    user_data_file_id = var.cloud_init_user_data_file_id
  }

  lifecycle {
    # Cloud-init keeps rewriting the user account block on the guest side; drift
    # here is expected and re-applying it would recreate the VM.
    ignore_changes = [initialization[0].user_account]

    precondition {
      condition     = var.disk_gb >= 10
      error_message = "Disks smaller than 10 GiB will not fit a useful Debian install."
    }
  }
}
