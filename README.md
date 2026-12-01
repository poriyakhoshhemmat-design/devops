<div align="center">

# Poriya Khoshhemmat

### DevOps Engineer — Linux · Containers-Orscheration · CI/CD · Observability · Database

*I build the plumbing that keeps products shipping: hardened Linux hosts, reproducible pipelines, orchestrated workloads, and dashboards that actually wake someone up at 3am.*

[![Linux](https://img.shields.io/badge/Linux-0b1f2a?style=for-the-badge&logo=linux&logoColor=white)](https://kernel.org)
[![Docker](https://img.shields.io/badge/Docker-0b1f2a?style=for-the-badge&logo=docker&logoColor=2496ED)](https://docker.com)
[![Kubernetes](https://img.shields.io/badge/Kubernetes-0b1f2a?style=for-the-badge&logo=kubernetes&logoColor=326CE5)](https://kubernetes.io)
[![GitLab CI](https://img.shields.io/badge/GitLab%20CI-0b1f2a?style=for-the-badge&logo=gitlab&logoColor=FC6D26)](https://about.gitlab.com)
[![Prometheus](https://img.shields.io/badge/Prometheus-0b1f2a?style=for-the-badge&logo=prometheus&logoColor=E6522C)](https://prometheus.io)
[![Grafana](https://img.shields.io/badge/Grafana-0b1f2a?style=for-the-badge&logo=grafana&logoColor=F46800)](https://grafana.com)
[![Elastic](https://img.shields.io/badge/ELK-0b1f2a?style=for-the-badge&logo=elastic&logoColor=005571)](https://elastic.co)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-0b1f2a?style=for-the-badge&logo=postgresql&logoColor=4169E1)](https://postgresql.org)
[![MariaDB](https://img.shields.io/badge/MariaDB-0b1f2a?style=for-the-badge&logo=mariadb&logoColor=003545)](https://mariadb.org)

</div>

---

## About

DevOps engineer focused on **infrastructure that survives contact with production**.
I work the full path — from bare-metal provisioning and network segmentation up
through container orchestration, delivery automation, and the observability stack
that tells you whether any of it is actually healthy.

- **Platform:** Debian/Ubuntu & RHEL family, systemd, firewalling, routing, TLS, DNS
- **Containers:** Docker, Compose, Docker Swarm, Kubernetes (kubeadm / managed)
- **Delivery:** GitLab CI/CD pipelines, artifact registries, blue/green & rolling deploys, Ansible, Terraform
- **Observability:** Prometheus + Alertmanager + Grafana, Loki, ELK (Elasticsearch / Logstash / Kibana), node & blackbox exporters
- **Data:** PostgreSQL streaming replication & failover, MariaDB Galera clusters, backup/restore drills
- **Edge:** Nginx / Traefik reverse proxies, Let's Encrypt automation, zero-downtime cutovers

> Prefer boring, documented, reproducible infrastructure over clever infrastructure.

---

## What I actually run

| Domain | What that means in practice |
|---|---|
| **Linux & Networking** | Hardened hosts, users/SSH/key policy, systemd units & timers, nftables/ufw rules, VLANs, static routing, DNS, MTU/segmentation debugging, reverse proxies with automated TLS |
| **Containers & Orchestration** | Multi-stage images, non-root containers, healthchecks, Compose stacks, Swarm services with rolling updates & secrets, Kubernetes Deployments/StatefulSets, Ingress, HPA, NetworkPolicies |
| **CI/CD & Automation** | GitLab CI pipelines (lint → test → build → scan → deploy), multi-environment stages, manual gates, container registry, Ansible roles & inventories, Terraform modules with remote state |
| **Monitoring & Logging** | Prometheus scrape design and recording rules, Alertmanager routing to real on-call channels, Grafana dashboards (USE / RED), Loki & ELK pipelines, retention and cardinality control |
| **Databases & HA** | PostgreSQL primary/standby with streaming replication and promotion, MariaDB Galera multi-master, PgBouncer pooling, pgBackRest / mariadb-backup schedules and restore tests |
| **Reliability** | Backup verification, disaster-recovery runbooks, capacity planning, upgrade playbooks, incident postmortems, SLOs and error budgets |

---

## Reference architecture

The shape most of my stacks converge on — delivery on the left, observability on the right, data tier at the bottom:

```mermaid
flowchart LR
    dev([Developer]) --> git[GitLab Repo]
    git --> ci[GitLab CI<br/>lint · test · build · scan]
    ci --> reg[(Container Registry)]
    reg --> deploy{Deploy target}
    deploy --> swarm[Docker Swarm<br/>services + secrets]
    deploy --> k8s[Kubernetes<br/>Deployments · Ingress · HPA]
    swarm --> db[(PostgreSQL<br/>primary + standby)]
    k8s --> db
    db --> galera[(MariaDB Galera<br/>3-node cluster)]
    swarm -.metrics.-> prom[Prometheus]
    k8s -.metrics.-> prom
    db -.exporters.-> prom
    prom --> am[Alertmanager] --> oncall([On-call])
    prom --> graf[Grafana]
    swarm -.logs.-> elk[ELK / Loki]
    k8s -.logs.-> elk
    elk --> graf
    nginx[Nginx / Traefik<br/>TLS + routing] --> swarm
    nginx --> k8s
```

---

## Toolchain

### Systems & networking

- Debian / Ubuntu / RHEL family, systemd (units, timers, journald), cron, logrotate
- nftables, ufw, fail2ban, SSH/PAM/sudo policy, sysctl & kernel tuning
- Nginx, Traefik, HAProxy, BIND / dnsmasq, Certbot (ACME automation)

### Containers & orchestration
- Docker Engine, BuildKit, multi-stage builds, Compose
- Docker Swarm: services, rolling updates, secrets/configs, overlay networks
- Kubernetes: kubeadm, k3s, Helm, kubectl, ingress-nginx, cert-manager
- containerd, Harbor / GitLab Container Registry

### Delivery & infrastructure as code
- GitLab CI/CD, Git (protected branches, review flow), pipeline templates/components
- Ansible (roles, inventories, vault), Terraform (modules, remote state)
- Bash/Python automation, Makefiles, pre-commit hooks

### Observability
- Prometheus, Alertmanager, Pushgateway, recording rules
- node_exporter, blackbox_exporter, postgres_exporter, mysqld_exporter, cAdvisor
- Grafana dashboards & unified alerting, provisioning-as-code
- Loki + Promtail, Elasticsearch + Logstash/Fluent Bit + Kibana, ILM policies

### Data
- PostgreSQL 15/16: streaming replication, PgBouncer, pgBackRest
- MariaDB 10.x/11.x: Galera, MaxScale, mariabackup
- Redis, logical & physical replication, backup/restore drills

---

## Selected work

| Repository | What it is |
|---|---|
| [`observability-stack`](https://github.com/poriyakhoshhemmat-design/observability-stack) | Prometheus + Alertmanager + Grafana + Loki in one Compose project: file-based discovery, 20 alert rules, provisioned dashboards, alert runbook |
| [`k8s-platform`](https://github.com/poriyakhoshhemmat-design/k8s-platform) | kubeadm HA baseline: audit policy, PSA namespaces, RBAC, quotas, ingress-nginx, cert-manager, kube-prometheus-stack, upgrade/DR runbooks |
| [`ci-templates`](https://github.com/poriyakhoshhemmat-design/ci-templates) | GitLab CI components for build, test, scan and deploy — with real convergence checks and automatic rollback |
| [`db-ha-playbooks`](https://github.com/poriyakhoshhemmat-design/db-ha-playbooks) | PostgreSQL streaming replication and MariaDB Galera: health checks, 21 alert rules, failover and restore drills |
| [`homelab-infra`](https://github.com/poriyakhoshhemmat-design/homelab-infra) | OpenTofu VMs on Proxmox + Ansible hardening, Docker/Swarm, kubeadm node prep, verification playbook |

Each one is validated by its own checks (compose model, `promtool`, `kubeconform -strict`, `shellcheck`, `ansible-playbook --syntax-check`, `tofu validate`).
They are private while they get polished — ask and I will grant access.

---

## How I work

1. **Reproducible or it didn't happen** — if it isn't in code, it's a rumor.
2. **Instrument first** — ship metrics, logs and alerts with the service, not after the outage.
3. **Restore-tested backups** — an untested backup is a hope, not a backup.
4. **Runbooks over heroics** — the fix should be written down before it's needed twice.

---

<div align="center">

![GitHub stats](https://github-readme-stats.vercel.app/api?username=poriyakhoshhemmat-design&show_icons=true&hide_border=true&theme=transparent&count_private=true)
![Top languages](https://github-readme-stats.vercel.app/api/top-langs/?username=poriyakhoshhemmat-design&layout=compact&hide_border=true&theme=transparent)

</div>

---

## Contact

- GitHub: [@poriyakhoshhemmat-design](https://github.com/poriyakhoshhemmat-design)
- Open to: platform engineering, SRE/DevOps contracts, infrastructure reviews

<sub>Profile source lives in this repository — `README.md` is the rendered page.</sub>
