# Lab architecture

## Topology

```
                    ┌──────────────────────────────┐
   Proxmox (pve)    │  cloud-init template 9000    │
                    └──────────────┬───────────────┘
                                   │ clone per node  (terraform/modules/vm)
     ┌─────────────────────────────┼──────────────────────────────┐
     │                             │                              │
 10.10.10.11-.13            10.10.10.21-.23                10.10.10.31-.33
 k8s control plane (3)      k8s workers (3)                swarm (3)      10.10.10.41 monitoring
 kubeadm, stacked etcd      apps, monitoring              managers+worker  Prometheus/Grafana/Loki
```

Single subnet, VLAN 10, gateway 10.10.10.1. Static addressing means the inventory
is stable: `cp1` is always `10.10.10.11`, no matter how many times it is rebuilt.

## Layers

| Layer | Owned by | Changes via |
|---|---|---|
| Machine (CPU, RAM, disk, NIC, IP) | **Terraform** — `terraform/envs/lab` | `tofu apply` |
| Operating system baseline | **Ansible** — `ansible/roles/common` | `ansible/playbooks/harden.yml` |
| Container engine | **Ansible** — `ansible/roles/docker` | `ansible/playbooks/docker.yml` |
| Swarm membership | **Ansible** — `ansible/roles/swarm` | `ansible/playbooks/swarm.yml` |
| Kubernetes node prep | **Ansible** — `ansible/roles/common/tasks/k8s-prereqs.yml` | `ansible/playbooks/k8s-prep.yml` |
| Cluster bootstrap + workloads | `k8s-platform` (kubeadm, kustomize) | `k8s-platform/bootstrap`, CI |
| Monitoring agent | **Ansible** — `ansible/roles/node_exporter` | `ansible/playbooks/monitoring.yml` |
| Monitoring stack | `observability/prometheus-stack` (in this monorepo) | cloned and composed by `ansible/playbooks/monitoring.yml` |

The boundary is the point: nothing in `terraform/` installs software, nothing in
`ansible/` creates hardware. Two tools, two directories, two Makefiles.

## Why static IPs and explicit VM IDs

- Cloud-init with DHCP gives you `10.10.10.57` on Monday and `.58` on Tuesday;
  the inventory, the certificate SANs and the DNS zone all break.
- Explicit `vm_id`s (111, 112, …) keep identity stable: rebuilding `worker2`
  replaces VM 122 rather than leaving orphaned disks that slowly fill the
  datastore.
- `tofu output inventory` emits the address map in Ansible-inventory shape, so
  the two halves can be diffed instead of trusted.

## Node sizing that actually runs this

| Role | vCPU | RAM | Disk | Note |
|---|---|---|---|---|
| control plane | 2 | 4 GiB | 40 GiB | etcd is disk-latency bound; SSD only |
| worker | 4 | 8 GiB | 80 GiB | image cache grows; 80 GiB is a floor |
| swarm manager | 2 | 4 GiB | 40 GiB | Raft log on disk |
| monitoring | 4 | 8 GiB | 120 GiB | Prometheus + Loki retention is the driver |

Below these numbers, `kubeadm` works and then OOMs during a rollout. The
`disk_gb >= 10` precondition in the VM module is a sanity check, not a sizing
policy.

## Boot order

1. `tofu apply` — VMs exist, cloud-init installed the SSH key.
2. `ansible/playbooks/harden.yml` — firewall and SSH policy before anything else runs.
3. `ansible/playbooks/docker.yml` — engine on every container host.
4. `ansible/playbooks/k8s-prep.yml` — kernel, containerd, kubelet (held, stopped).
5. `k8s-platform/bootstrap/01-init-control-plane.sh` on `cp1`, then joins.
6. `k8s-platform` addons (ingress, cert-manager, metrics-server, monitoring).
7. `ansible/playbooks/swarm.yml` — independent of Kubernetes; either or both.
8. `ansible/playbooks/monitoring.yml` — the stack that watches the rest.
9. `make check` — prove it, do not assume it.

## What lives where, deliberately

- **Secrets**: none in git. Terraform reads the Proxmox token from the environment
  (`PROXMOX_VE_API_TOKEN`); Ansible installs software and needs none, and the
  pieces that do (`.env` files, DB passwords) are placeholders the operator
  replaces.
- **State**: Terraform state belongs in a remote backend (commented example in
  `terraform/envs/lab/main.tf`). Local state plus a laptop disk is a lab that
  cannot be rebuilt by someone else.
- **Alert rules**: only in `observability/prometheus-stack`. Two sources of truth for an alert
  is one alert too many.
- **The monitoring stack is not duplicated**: `ansible/playbooks/monitoring.yml`
  clones this monorepo and runs `docker compose` inside `observability/prometheus-stack/`.
