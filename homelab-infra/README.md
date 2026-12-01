# homelab-infra

The lab as code: VMs from Proxmox, hosts hardened by Ansible, Docker and Swarm
configured from variables, Kubernetes nodes prepared for `kubeadm`, and one
`make check` that tells you whether any of it regressed.

Two tools, one job each:

- **OpenTofu / Terraform** creates machines (`terraform/`) — predictable, immutable, static IPs, cloud-init keys.
- **Ansible** configures machines (`playbooks/`, `roles/`) — idempotent, ordered, verifiable.

Terraform does not configure software and Ansible does not create hardware.
Mixing them is how labs end up with hand-edited `/etc` files nobody can explain.

## What it builds

| Layer | Tool | Result |
|---|---|---|
| VMs | `terraform/envs/lab` | 10 VMs on Proxmox: 3 control planes, 3 workers, 3 Swarm nodes, 1 monitoring host |
| Baseline | `playbooks/harden.yml` | users + keys, sshd hardened, ufw default-deny, fail2ban, chrony, unattended security updates |
| Engine | `playbooks/docker.yml` | Docker CE from the official repo, `daemon.json` with log limits and address pools, compose plugin |
| Swarm | `playbooks/swarm.yml` | manager init with token distribution, worker joins, node labels |
| Kubernetes | `playbooks/k8s-prep.yml` | swap off, overlay+br_netfilter, containerd `SystemdCgroup`, kubelet pinned and stopped |
| Monitoring agent | role `node_exporter` | pinned binary + checksum, hardened systemd unit, textfile collector |
| Monitoring stack | `playbooks/monitoring.yml` | clones `observability-stack`, starts it, waits for Prometheus `/ready` |
| Verification | `playbooks/verify.yml` | report + assertions that swap stays off and the firewall stays up |

## Quick start

```bash
# 1. machines
cd terraform/envs/lab
cp terraform.tfvars.example terraform.tfvars   # endpoint, API token, SSH key
tofu init && tofu plan && tofu apply

# 2. configuration
cd ../..
ansible-galaxy collection list >/dev/null      # no collections required
ansible all -i inventory/hosts.yml -m ping
make site                                      # harden + docker + k8s prep + swarm + monitoring
make check                                     # read-only verification
```

Use `--check --diff` before the first real run on a host you care about:

```bash
ansible-playbook -i inventory/hosts.yml playbooks/harden.yml --check --diff --limit cp1
```

## Layout

```
ansible.cfg               pipelining, become, SSH multiplexing
inventory/hosts.yml       groups: control_plane, workers, swarm, observability
group_vars/all.yml        packages, sshd policy, firewall defaults, timezone
group_vars/docker.yml     daemon.json values, swarm settings
playbooks/                site, harden, docker, k8s-prep, swarm, monitoring, verify
roles/
  common/                 baseline + k8s-prereqs.yml (included, not always applied)
  docker/                 repo, install, daemon.json, group membership
  node_exporter/          checksum-pinned binary, systemd hardening, ufw rule
  swarm/                  init/join with token handoff, labels
terraform/
  modules/vm/             one VM, cloned from a cloud-init template
  envs/lab/               the lab: node map with IPs, IDs, sizes
```

## Decisions and why

- **Checksums on downloads.** `node_exporter_sha256` is pinned in role defaults; a mismatch fails the task. Downloading a monitoring binary without verifying it is how a lab becomes someone else's botnet.
- **UFW rules before enabling.** SSH is allowed first, then `ufw --force enable`. Enabling first locks you out of a remote host.
- **sshd validated before restart.** The template is written with `validate: sshd -t -f %s`, so a bad config never reaches a live sshd.
- **kubelet installed, held, stopped.** Installing it does not start a half-configured node; the cluster bootstrap (`k8s-platform`) decides when.
- **Docker log limits in `daemon.json`.** `local` driver with 50 MB × 3 per container. Without this, one chatty container fills `/var` and takes the host down.
- **`userland-proxy: false` + custom address pools.** Avoids the default 172.17/16 collision the moment you run two Docker hosts on the same L2 segment.
- **Static IPs in a node map.** Cloud-init gets a static address, so the Ansible inventory never depends on DHCP lease order.
- **No Ansible collections.** Everything is `ansible.builtin`; there is no `requirements.yml` to drift and no collection version to pin. Where a collection would be convenient (`authorized_key`), the builtin equivalent is used.
- **Monitoring stack from a separate repo.** `observability-stack` owns its own compose file and rules; this repo only starts it. No duplicated alert definitions.

## Verification status

| Check | Status |
|---|---|
| `ansible-playbook --syntax-check` on all 7 playbooks | passing |
| `tofu validate` (provider bpg/proxmox, no credentials needed) | passing |
| `tofu fmt -check` | clean |
| Host-level run against real machines | not executed here — no lab reachable from the authoring environment. `make check` is what proves a run |

## License

MIT
