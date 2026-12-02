# infrastructure-as-code

The machines, and then their configuration. Two tools, two directories, one
contract:

| Half | Tool | Directory | Owns |
|---|---|---|---|
| **Provisioning** | OpenTofu / Terraform | [`terraform/`](terraform) | VMs, CPU/RAM/disk, NICs, static IPs, cloud-init key injection |
| **Configuration** | Ansible | [`ansible/`](ansible) | users, SSH policy, firewall, chrony, Docker, Swarm, kubeadm prep, verification |

Terraform does not install software on a host, and Ansible does not create
hardware. Keeping them in separate directories with separate Makefiles is the
point of this layout — mixing them produces labs nobody can rebuild.

```
terraform/  ──creates──>  [ VMs with static IPs ]  ──configured by──>  ansible/
                             10.10.10.11 … 10.10.10.41
```

## The contract between the halves

Terraform's only obligation is that the machines exist, are reachable, and have an
SSH key for the `ops` user. Ansible's only assumption is a fresh Debian/Ubuntu
host reachable as `ops` with sudo.

| Handoff | Where it lives | Format |
|---|---|---|
| Hostnames and IPs | `terraform/envs/lab/main.tf` (`local.nodes`) ↔ `ansible/inventory/hosts.yml` | static addresses, identical names (`cp1`, `worker1`, `swarm1`, `obs1`) |
| SSH access | `var.ssh_public_key` (cloud-init) → `admin_users[0].ssh_public_key` | same public key |
| Node sizing | `local.nodes[*].cores / memory_mb / disk_gb` | module enforces a floor; sizing policy lives in `docs/architecture.md` |

`tofu output inventory` prints the address map in Ansible-inventory shape, so the
two files cannot drift silently.

## Order of operations

```bash
# 1. provision (needs a Proxmox API token)
cd terraform/envs/lab
cp terraform.tfvars.example terraform.tfvars     # endpoint, token, SSH key
tofu init && tofu plan && tofu apply
tofu output inventory                            # hostname -> address

# 2. configure (needs SSH only)
cd ../../ansible
ansible all -m ping                              # reachability before anything else
make site                                        # harden → docker → k8s prep → swarm → monitoring
make check                                       # read-only verification
```

Or from this directory: `make provision`, `make configure`, `make check`,
`make validate`.

## What each half contains

**`terraform/`**
- `modules/vm` — one VM cloned from a cloud-init template: static IP, CPU model,
  disk with `discard`/`ssd`/`iothread`, guest agent, NIC firewall flag; refuses
  disks under 10 GiB.
- `envs/lab` — the lab: 10 VMs (3 control planes, 3 workers, 3 Swarm nodes,
  1 monitoring) with explicit VM IDs so a rebuild keeps identity.
- Optional S3 remote state (commented) so the lab is not tied to one workstation.

**`ansible/`**
- `roles/common` — baseline: packages, timezone, admin users + keys, sshd
  (validated before restart), ufw default-deny, fail2ban, chrony, unattended
  security upgrades; plus `ansible/roles/common/tasks/k8s-prereqs.yml` (swap off,
  overlay/br_netfilter, containerd `SystemdCgroup`, pinned kubelet).
- `roles/docker` — official repo, `daemon.json` with log limits and address
  pools, compose plugin, group membership.
- `roles/swarm` — manager init with token handoff, worker joins, node labels.
- `roles/node_exporter` — checksum-pinned binary, hardened systemd unit, textfile
  collector, ufw rule.
- `playbooks/` — `site`, `harden`, `docker`, `k8s-prep`, `swarm`, `monitoring`,
  `verify`.
- Zero collections: everything is `ansible.builtin`.

## Design decisions

- **Static addressing on both sides.** DHCP moves a host to `.57` and the
  inventory, certificate SANs and DNS zone all break. One address per name, in two
  files, cross-checkable with `tofu output`.
- **Explicit VM IDs.** Rebuilding `worker2` replaces VM 122 instead of leaving an
  orphaned disk behind.
- **Role paths are relative.** Playbooks reference `ansible/roles/common`, so the syntax
  gate passes from the monorepo root, from `ansible/`, and from CI without
  exporting `ANSIBLE_CONFIG`.
- **Validation before restart.** The `sshd` template is written with
  `validate: sshd -t -f %s`; a broken config never reaches a live daemon.
- **Firewall ordering.** SSH is allowed *before* `ufw --force enable`, otherwise
  the first run locks you out of the host.
- **Checksums on downloads.** `node_exporter_sha256` is pinned in role defaults; a
  mismatch fails the task.
- **The monitoring stack is cloned, not copied.** `ansible/playbooks/monitoring.yml` clones
  this monorepo and runs `docker compose` in `observability/prometheus-stack/`, so alert
  rules exist exactly once.

## Verification status

| Check | Status |
|---|---|
| `ansible-playbook --syntax-check` — 7 playbooks, from monorepo root and from `ansible/` | passing |
| `tofu init -backend=false && tofu validate` (bpg/proxmox provider) | passing |
| `tofu fmt -check -recursive` | clean |
| Run against real Proxmox VMs / hosts | not executed here — no lab reachable from the authoring environment. `make check` is what proves a run. |

## Layout

```
infrastructure-as-code/
├── Makefile              provision / configure / validate shortcuts
├── ansible/
│   ├── Makefile          syntax, ping, site, harden, docker, k8s, swarm, monitoring, check
│   ├── ansible.cfg       pipelining, become, SSH multiplexing
│   ├── inventory/        groups: control_plane, workers, swarm, observability
│   ├── group_vars/       all.yml, docker.yml
│   ├── playbooks/        one entry point per concern
│   └── roles/            common, docker, node_exporter, swarm
├── terraform/
│   ├── Makefile          init, plan, apply, fmt, validate, output
│   ├── modules/vm/       one VM: clone + cloud-init
│   └── envs/lab/         the 10-VM lab definition
└── docs/architecture.md  topology, sizing, boot order
```
