output "inventory" {
  description = "Copy into inventory/hosts.yml, or pipe into ansible --limit"
  value = {
    for name, vm in module.vm : name => {
      ansible_host = trimsuffix(vm.ipv4_addresses[1][0], "/24")
      vm_id        = vm.vm_id
    }
  }
}

output "vm_ids" {
  description = "VM IDs by name"
  value       = { for name, vm in module.vm : name => vm.vm_id }
}
