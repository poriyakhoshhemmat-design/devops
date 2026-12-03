# ansible — configuration half

Everything that happens *after* a machine exists: users, SSH, firewall, time,
container engine, orchestrator membership, monitoring agent, verification.

Terraform creates the VM; this directory makes it a host you would trust.

## Entry points

| Command | Playbook | What it does |
|---|---|---|
| `make site` | `playbooks/site.yml` | full converge: harden → docker → k8s prep → swarm → monitoring |
| `make harden` | `playbooks/harden.yml` | baseline security only (safe first run on any host) |
| `make docker` | `playbooks/docker.yml` | Docker CE + `daemon.json` + compose plugin |
| `make k8s` | `playbooks/k8s-prep.yml` | swap off, kernel modules, containerd, kubelet pinned+stopped |
| `make swarm` | `playbooks/swarm.yml` | manager init, token handoff, worker joins, labels |
| `make monitoring` | `playbooks/monitoring.yml` | clone the monorepo, start `observability/prometheus-stack` |
| `make check` | `playbooks/verify.yml` | read-only health report + assertions |
| `make syntax` | — | `--syntax-check` on all 7 playbooks |
| `make diff PLAN=harden` | — | `--check --diff` dry run |

```bash
cd ansible
ansible all -m ping            # reachability first
make harden --limit cp1        # or: ansible-playbook -i inventory/hosts.yml playbooks/harden.yml --limit cp1
```

## Roles

| Role | Scope | Notable behaviour |
|---|---|---|
| `common` | every host | packages, timezone, admin users + keys, sshd (validated before restart), ufw default-deny with SSH allowed first, fail2ban, chrony, unattended **security** upgrades (no auto-reboot on control planes) |
| `roles/common/tasks/k8s-prereqs.yml` | kubernetes group | swap off + fstab, overlay/br_netfilter persisted, sysctls, containerd with `SystemdCgroup`, kubelet/kubeadm/kubectl installed and **held**, kubelet left stopped |
| `docker` | docker hosts | official apt repo (deb822), engine + buildx + compose plugin, `daemon.json` (local log driver 50m×3, address pools, `no-new-privileges`, metrics), group membership, daemon answers check |
| `swarm` | swarm group | idempotent init on the first manager, `join-token -q` fetch, joins for managers and workers, node labels, cluster report |
| `node_exporter` | all by playbook | pinned version + **sha256**, hardened systemd unit (`ProtectSystem=strict`, `NoNewPrivileges`), textfile collector, ufw allow from the scrape sources |

No collections required — `ansible.builtin` only. Where a collection would be
convenient (`ansible.posix.authorized_key`, `community.general.modprobe`) the
builtin equivalent is used: `file` + `copy` for keys, `command: modprobe`.

## Variables that matter

`group_vars/all.yml`: `timezone`, `common_packages`, `admin_users`, `sshd_*`,
`ufw_allowed_tcp`, `ufw_enabled`, `node_exporter_*`.
`group_vars/docker.yml`: `docker_log_driver`, `docker_*` daemon values,
`docker_swarm_*`.

Per-host in `inventory/hosts.yml`: `install_kubernetes`, `install_docker`,
`node_labels`, `swarm_role`.

## Safety notes

- **sshd is validated, not trusted.** `validate: /usr/sbin/sshd -t -f %s` means a
  template mistake fails the task instead of the next login.
- **The firewall cannot lock you out.** Rules are added before `ufw --force enable`.
- **Kubelet is held and stopped.** A routine `apt upgrade` cannot move a node out
  of version skew, and a half-configured kubelet does not start by itself.
- **`make check` asserts regressions**, not just reports them: swap must stay off,
  ufw must stay active, sshd must refuse password auth.

## What has not been run here

`ansible-playbook --syntax-check` passes for all seven playbooks, from the
monorepo root and from this directory. A real run needs reachable hosts — use
`make harden` with `--check --diff` first.
