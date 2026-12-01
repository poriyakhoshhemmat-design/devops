# terraform — provisioning half

Machines only. No software configuration — that is `../ansible/`.

```
modules/vm/     one VM: clone a cloud-init template, static IP, disk, NIC, agent
envs/lab/       the lab: 10 VMs with explicit IDs and static addresses
```

## Entry points

```bash
cd terraform
make init      # init provider (bpg/proxmox), no backend
make plan
make apply
make output    # hostname -> address, in inventory shape
make validate  # init -backend=false + validate (no credentials needed)
make fmt       # canonical formatting
```

Or from `envs/lab` directly:

```bash
cd envs/lab
cp terraform.tfvars.example terraform.tfvars   # endpoint, API token, SSH public key
tofu init && tofu plan
```

## What the module guarantees

| Guarantee | How |
|---|---|
| Reproducible identity | explicit `vm_id` per node (111, 112, … 141) |
| Predictable addressing | static `ip_address` in cloud-init, no DHCP |
| Key-only access | `ssh_public_keys` injected; `password = null` |
| Live resize without reinstall | `disk.discard`, `iothread`, `ssd`, guest agent + `trim` |
| No silently tiny disks | `precondition: disk_gb >= 10` |
| Drift tolerance where it is expected | `ignore_changes` on the cloud-init user account block, which the guest rewrites |

## Lab definition

`envs/lab/main.tf` holds one map — `local.nodes` — that is the single source of
truth for names, IDs, addresses and sizing:

| Group | Hosts | vCPU / RAM / Disk |
|---|---|---|
| Kubernetes control plane | cp1–cp3 `10.10.10.11–13` | 2 / 4 GiB / 40 GiB |
| Kubernetes workers | worker1–3 `10.10.10.21–23` | 4 / 8 GiB / 80 GiB |
| Docker Swarm | swarm1–3 `10.10.10.31–33` | 2 / 4 GiB / 40 GiB |
| Monitoring | obs1 `10.10.10.41` | 4 / 8 GiB / 120 GiB |

Sizing rationale is in `../docs/architecture.md`; the module only enforces the
10 GiB floor, not a policy.

## State

Local state by default. The S3 backend block in `envs/lab/main.tf` is commented —
uncomment and create the bucket before more than one person touches this, or the
lab becomes a machine-specific pet.

Never commit: `*.tfstate`, `*.tfvars` (only `*.tfvars.example` is tracked),
`.terraform/`. All four are gitignored.

## Validation

```bash
make validate   # tofu init -backend=false && tofu validate
make fmt        # tofu fmt -recursive
```

`tofu validate` type-checks every variable, resource attribute and module output
against the `bpg/proxmox` provider schema without credentials or a reachable
Proxmox host. What it cannot prove is that the template VM ID exists or that the
API token has rights — `tofu plan` against the real server is that gate.
