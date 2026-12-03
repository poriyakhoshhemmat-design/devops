<div align="center">

# Poriya Khoshhemmat - DevOps - Platform Engineer - SRE

### DevOps engineering monorepo — Linux · Containers & Orchestration · CI/CD · Observability · Database · Infrastructure as code

*Thirteen sections of building blocks, each with the runbooks that make it survivable — pick one option per layer.*

**Read it as a menu, not a diagram of one deployment.** Swarm and Kubernetes are
alternatives; PostgreSQL and MariaDB are alternatives. `## Architecture` below states which
layer chooses what, and why.

[![Linux](https://img.shields.io/badge/Linux-0b1f2a?style=for-the-badge&logo=linux&logoColor=white)](https://kernel.org)
[![Docker](https://img.shields.io/badge/Docker-0b1f2a?style=for-the-badge&logo=docker&logoColor=2496ED)](https://docker.com)
[![Kubernetes](https://img.shields.io/badge/Kubernetes-0b1f2a?style=for-the-badge&logo=kubernetes&logoColor=326CE5)](https://kubernetes.io)
[![GitLab CI](https://img.shields.io/badge/GitLab%20CI-0b1f2a?style=for-the-badge&logo=gitlab&logoColor=FC6D26)](https://about.gitlab.com)
[![Prometheus](https://img.shields.io/badge/Prometheus-0b1f2a?style=for-the-badge&logo=prometheus&logoColor=E6522C)](https://prometheus.io)
[![Grafana](https://img.shields.io/badge/Grafana-0b1f2a?style=for-the-badge&logo=grafana&logoColor=F46800)](https://grafana.com)
[![Elastic](https://img.shields.io/badge/ELK-0b1f2a?style=for-the-badge&logo=elastic&logoColor=005557)](https://elastic.co)
[![PostgreSQL](https://img.shields.io/badge/PostgreSQL-0b1f2a?style=for-the-badge&logo=postgresql&logoColor=4169E1)](https://postgresql.org)
[![MariaDB](https://img.shields.io/badge/MariaDB-0b1f2a?style=for-the-badge&logo=mariadb&logoColor=003545)](https://mariadb.org)

</div>

---

## About

DevOps engineer working the full path: **Linux and networking → containers and
orchestration → delivery automation → observability → data platforms**.

This repository is the code behind that sentence. Each directory is a working
subsystem with its own `Makefile`, configs, alert rules and runbook — not
a snippet collection. Read it the way you would read a handover: start with the
runbook, then the config it describes.

> Prefer boring, documented, reproducible infrastructure over clever infrastructure.

**Start with these three, in this order:**

| Read | What it answers |
|---|---|
| [`docs/field-notes.md`](docs/field-notes.md) | the failures found while building this, and what each one changed |
| [`docs/decisions/`](docs/decisions) | why the design is what it is, including the options that were rejected |
| [`CHANGELOG.md`](CHANGELOG.md) | what changed recently, and what it replaced |

After that it is a menu: pick the section that matches the problem in front of you. Each
section README stands alone and ends with the commands to run it.

The loop that keeps this from rotting is in [`docs/maintenance.md`](docs/maintenance.md);
reporting a problem is covered by [`SECURITY.md`](SECURITY.md).

## What's inside

| Directory | What it is |
|---|---|---|
| [`helm/`](helm) | 13 production releases as **values only** (no vendored charts): ingress-nginx, cert-manager, external-secrets, vault, kube-prometheus-stack, loki, postgres (CloudNativePG), cassandra (cass-operator), clickhouse (Altinity), kafka (Strimzi/KRaft), redis, velero, argocd — every one pinned in [`helmfile.yaml`](helm/helmfile.yaml) with wave ordering, every image routed through Nexus |
| [`observability/`](observability) — [`prometheus-stack/`](observability/prometheus-stack) | Metrics-first: Prometheus 2.53 + Alertmanager + Grafana 11 + Loki 3, file-based target discovery, provisioned datasources and dashboards, zero-dependency config generator |
| [`observability/zabbix/`](observability/zabbix) | The monitoring system that owns the network: agent/SNMP polling, 4 docs (architecture, templates+discovery, SNMPv3 & traps, alerting+escalation), tuned server/agent2 configs, API onboarding, audit script, 2 runbooks |
| [`observability/elk-stack/`](observability/elk-stack) | Logs you can search and keep: Elasticsearch 8.15 + Kibana + Logstash + Filebeat, data streams with an ILM hot→warm→cold→delete policy, ECS-normalised ingest, ssl/roles/API keys, 4 docs, 3 runbooks |
| [`kubernetes/`](kubernetes) | Three parts: [`kubeadm/`](kubernetes/kubeadm) — the cluster explained, 9 scripts + 10 documents (what init/join really do phase by phase, kube-vip HA + quorum, etcd quota/defrag/snapshot/restore, the 1-year certs, upgrade order, offline images, symptom→cause); [`kubespray/`](kubernetes/kubespray) — the maintained path, pinned v2.26.0 / k8s v1.31.4, install **and** upgrade playbooks, **fully offline — every binary from a Nexus raw repo and every image through five Nexus docker proxies**; [`manifests/`](kubernetes/manifests) — the reference library, 9 standalone kustomizations (workloads, HA, routing+canary, RBAC, NetworkPolicy, hardened security, storage+snapshots, SLO rules, autoscaling). Plus `addons/`, `apps/` overlays, `platform/` quotas and 4 runbooks |
| [`aws/`](aws) | The cloud, done properly: account/OU structure with 5 SCPs (root user, region lock, detection protection, IMDSv2, no long-lived keys), a 3-tier × 3-AZ **network module** with gateway endpoints free and interface endpoints opt-in, Terraform state bootstrap (S3 + DynamoDB lock + object lock), GitHub OIDC trust with a pinned `sub`, CloudTrail bucket policy with a deny-delete clause, and 9 documents: identity evaluation order, **EKS's five differences** (CNI IP exhaustion, Pod Identity vs IRSA, upgrade order), Multi-AZ vs Aurora + PITR, detection in a separate account, the six line items that are not compute (NAT $33/mo, cross-AZ, CloudWatch, endpoints), RTO/RPO table, and symptom→cause |
| [`gcp/`](gcp) | The other cloud, and its **hierarchy-based** model: 6 org policy constraints (no SA keys, no public buckets, no default-SA Editor, no external IPs, EU-only, OS Login), a **global VPC** module (regional subnets, Cloud NAT with reserved IPs, Private Google Access), org-policy-aware preflight that names the credential *type*, and 7 documents: why projects are cheap, global-VPC egress arithmetic, **Workload Identity Federation with the attribute condition that closes the any-repo hole**, Autopilot vs Standard, Spanner-is-a-rewrite, GCS minimum-storage-duration, VPC-SC vs org policy |
| [`ci-templates/`](ci-templates) | Six GitLab CI components: node-test, shellcheck, docker-build, security-scan, deploy-swarm, deploy-k8s — deploys wait for convergence and roll back |
| [`relational/`](relational) | Engines where the schema is the feature: [`single-node/`](relational/single-node) — one-node **PostgreSQL 16**, **MySQL 8.4**, **MariaDB 11.4**, **SQL Server 2022**, each with tuning flags, init SQL, a backup script and its own gotcha list; [`cluster/`](relational/cluster) — Postgres streaming + Patroni/PgBouncer, MariaDB Galera 3-node + MaxScale/HAProxy; [`runbooks/`](relational/runbooks) — failover, node recovery, restore drills |
| [`nosql/`](nosql) | Where the schema is the application's problem: [`single-node/redis`](nosql/single-node/redis) (**cache, queue or session store** — the three settings that decide which, and the failure each one causes) and [`single-node/mongodb`](nosql/single-node/mongodb) (**a one-member replica set**, because a standalone cannot run transactions, change streams or `retryWrites`); [`cluster/redis`](nosql/cluster/redis) — Sentinel, 3 data nodes + 3 sentinels, quorum 2, split-brain guard; [`cluster/mongodb`](nosql/cluster/mongodb) — 3-member replica set, **PSS not PSA** (an arbiter is a vote, not a copy), `w:majority`, oplog window |
| [`proxmox/`](proxmox) | The virtualisation platform as a book: concepts (KVM vs LXC, pmxcfs, daemons), cluster/quorum/HA/fencing, network design (bonds, MTU, Ceph networks, corosync rings), guest design, access & hardening, operations, troubleshooting — plus [`storage/`](proxmox/storage) (Ceph vs ZFS vs NAS) and [`wireguard/`](proxmox/wireguard) (the site-to-site link), configs, audit script and 12 runbooks |
| [`object-storage/`](object-storage) — [`silo/`](object-storage/silo) | S3-compatible object storage, two sites, one namespace: object-storage concepts, erasure-set architecture and quorum maths, site topology and capacity, **site replication** vs per-bucket replication, ILM/heal/upgrades, KMS + bucket policies, application wiring, 3 runbooks. The section README compares it with MinIO/Ceph RGW/Garage/cloud S3 and states the conventions (one bucket per app, no public buckets, lifecycle from day one) |
| [`nexus/`](nexus) | Artifact repository: proxy/hosted/group model, the exact repository inventory with group ordering as a security control, CI wiring (npm/pip/maven/docker), tasks/backup/restore, roles and content selectors, Groovy provisioning, 4 runbooks |
| [`devsecops/`](devsecops) | Security as gates, not a phase: the [gate ladder](devsecops/README.md) (which control catches which defect), a [reference CI pipeline](devsecops/pipeline/security-pipeline.gitlab-ci.yml) wiring secrets → SCA → SAST → build → image → SBOM+sign → DAST → policy-verify, [supply chain](devsecops/supply-chain) (syft SBOM, keyless cosign sign + attest), [Kyverno policies](devsecops/policy) (digest-pinned, signed-only, no privileged, scoped PSA), [secrets](devsecops/secrets) (gitleaks config, pre-commit, the rotation playbook) |
| [`devsecops/sast/`](devsecops/sast) | Static analysis, one directory per tool: [`snyk/`](devsecops/sast/snyk) (SCA + Code + IaC, `monitor` for CVEs disclosed after the build), [`trivy/`](devsecops/sast/trivy) (deps, secrets, misconfig, images, SBOM), [`sonarqube/`](devsecops/sast/sonarqube) (real SAST + quality gate on new code); plus [`devsecops/sast/docs/findings-policy.md`](devsecops/sast/docs/findings-policy.md): severity → gate mapping, SLAs, dedupe, suppressions that expire |
| [`devsecops/dast/`](devsecops/dast) | Dynamic analysis: [`owasp-zap/`](devsecops/dast/owasp-zap) baseline/full/API/authenticated plans, alert thresholds, WAF reality; [`devsecops/dast/docs/authorized-testing.md`](devsecops/dast/docs/authorized-testing.md) and `scope/*.yaml` — an active scan is an attack and needs a name on it |
| [`infrastructure-as-code/`](infrastructure-as-code) | Two clean halves: [`terraform/`](infrastructure-as-code/terraform) provisions Proxmox VMs, [`ansible/`](infrastructure-as-code/ansible) configures them (sshd validated before restart, ufw before enable, chrony, fail2ban, Docker, Swarm, kubeadm prep, verification) |
| [`docs/stack-matrix.md`](docs/stack-matrix.md) | What "set up" actually includes per stack — host hardening, Swarm update policies, kubeadm HA, pipeline shape, Prometheus design, Postgres/MariaDB HA |

## Architecture

This repository is a **catalogue of building blocks**, not one giant stack. Nothing here is
deployed together by default: most layers have alternatives, and a real project picks **one
option per layer**.

To be explicit about the two that are most often misread:

- **Docker Swarm and Kubernetes are alternatives**, not stages of one pipeline. A project uses
  one of them.
- **PostgreSQL and MariaDB are alternatives**, not a chain. The Galera cluster is not "downstream
  of" Postgres — it is what you pick instead of it when you need synchronous multi-writer
  replication.

```
        ┌────────────────────── shared substrate ──────────────────────┐
        │ Proxmox + Ceph/PBS     ·   Nexus (packages + images)         │
        │ Terraform provisions VMs   ·   Ansible configures hosts      │
        │ GitLab CI: lint → test → scan → build → deploy               │
        │ Zabbix (hosts, network)    ·   Prometheus + Grafana (svcs)   │
        └──────────────────────────────┬───────────────────────────────┘
                                       │
                      one option per layer, per project
                                       │
   ┌───────────────────────────────────┴────────────────────────────────────┐
   │                                                                        │
   │  Stack A — one site, one team            Stack B — HA, multi-team      │
   ├────────────────────────────────────────────────────────────────────────┤
   │  runtime   Compose ──or── Swarm          Kubernetes (kubeadm HA)       │
   │  ingress   Nginx on the VM              ingress-nginx + cert-manager   │
   │  data      PostgreSQL ──or── MariaDB    PostgreSQL + Patroni           │
   │            (single node)                ──or── MariaDB Galera          │
   │  storage   ZFS / host volume            local-path + Velero            │
   │  secrets   Ansible-managed .env         Vault + External Secrets      │
   └────────────────────────────────────────────────────────────────────────┘
```

| Layer | Options in this repo | Choose by |
|---|---|---|
| Orchestration | [`kubernetes/`](kubernetes) · [`relational/single-node/postgresql/docker-compose.yml`](relational/single-node/postgresql/docker-compose.yml) · [`ci-templates/templates/deploy-swarm`](ci-templates/templates/deploy-swarm) | one team, a handful of services → Compose/Swarm. Multiple teams, CRDs, operators, RBAC boundaries → Kubernetes |
| Relational data | PostgreSQL (single or Patroni) · MariaDB (single or Galera) · MySQL · MSSQL | what the application already speaks, then: read scaling and streaming replication → PostgreSQL; synchronous multi-writer → Galera; an existing Windows/ERP stack → MSSQL |
| Observability | Prometheus + Grafana · Zabbix · ELK | metrics and SLOs → Prometheus; hosts, SNMP and network gear → Zabbix; searchable long-retention logs → ELK. Running all three is a choice, not a requirement |
| Secrets | Ansible-managed files · Vault + External Secrets | a single small host → Ansible. A cluster with many workloads and rotation → Vault |
| Ingress / TLS | Nginx on the VM · ingress-nginx + cert-manager | with Compose/Swarm → Nginx and ACME on the host; with Kubernetes → the ingress controller and cert-manager |

Every section applies on its own. `kubernetes/manifests/` does not assume MariaDB exists;
`relational/cluster/` does not assume a cluster orchestrator, and `nosql/cluster/` does not
assume the relational engines exist. The dependency that *is* real is
the substrate: everything is provisioned by [`infrastructure-as-code/`](infrastructure-as-code)
and pulls its images and packages from [`nexus/`](nexus).

## Quick start

```bash
# observability: three stacks, pick the ones you need
cd observability/prometheus-stack && make up     # metrics + Grafana  :3000
cd observability/zabbix         && make up     # SNMP/hosts/on-call  :8080
cd observability/elk-stack      && make up     # searchable logs     :5601

# data: pick one engine, then one topology
cd relational/single-node/postgresql && docker compose up -d --wait   # one node
cd relational && make pg-up && make pg-status                  # primary + replica
cd relational && make galera-up && make galera-status         # 3-node Galera cluster
cd nosql/cluster/redis && docker compose up -d                # 3 data nodes + 3 sentinels

# kubernetes: kubeadm path (kubeadm/), kubespray path (kubespray/)
cd kubernetes && make platform && make addons && make apply OVERLAY=staging

# security: the scripts run against your repo/registry, no credentials needed for a dry run
cd devsecops/sast/trivy && ./scripts/trivy-scan.sh fs ../

# artifacts: nexus provisioning (dry-run) + bootstrap
cd nexus && make bootstrap

# object storage: silo bootstrap (dry-run)
cd object-storage/silo && ./scripts/silo-bootstrap.sh --dry-run

# proxmox platform: read the book, then audit the cluster
cd proxmox && make audit

# infrastructure: VMs first, then configuration
cd infrastructure-as-code/terraform/envs/lab && tofu init && tofu apply
cd ../../ansible && make site && make check
```

## What I actually run

| Domain | What that means in practice |
|---|---|
| **Linux & Networking** | Hardened hosts, SSH/key policy, systemd units & timers, nftables/ufw, VLANs, static routing, DNS, MTU debugging, reverse proxies with automated TLS |
| **Containers & Orchestration** | Multi-stage images, non-root containers, healthchecks, Compose stacks, Swarm services with rolling updates & secrets, Deployments/StatefulSets, Ingress, HPA, NetworkPolicies |
| **CI/CD & Automation** | GitLab pipelines (lint → test → build → scan → deploy), multi-environment stages, manual gates, registries, Ansible roles & inventories, Terraform modules |
| **Monitoring & Logging** | Prometheus scrape design and recording rules, Alertmanager routing, Grafana USE/RED dashboards, Loki & ELK pipelines, retention and cardinality control |
| **Databases & HA** | PostgreSQL primary/standby with promotion, MariaDB Galera multi-master, PgBouncer pooling, pgBackRest / mariabackup schedules and restore tests |
| **Reliability** | Backup verification, DR runbooks, capacity planning, upgrade playbooks, postmortems, SLOs |

## Toolchain

**Systems** — Debian/Ubuntu/RHEL, systemd, nftables/ufw/fail2ban, SSH/PAM/sudo policy, sysctl tuning, Nginx/Traefik/HAProxy, BIND/dnsmasq, Certbot

**Containers** — Docker Engine + BuildKit, Compose, Swarm (services, secrets, rolling updates, overlay networks), Kubernetes (kubeadm, k3s, Helm, ingress-nginx, cert-manager), containerd, Harbor/GitLab Registry

**Delivery** — GitLab CI/CD components, protected branches/environments, BuildKit cache, Trivy gates, Ansible (roles, inventories), Terraform/OpenTofu (modules, remote state), Bash/Python tooling

**Observability** — Prometheus, Alertmanager, Pushgateway, recording rules, node/blackbox/postgres/mysqld exporters, cAdvisor, Grafana provisioning-as-code, Loki + Promtail, Elasticsearch + Logstash/Fluent Bit + Kibana

**Data** — PostgreSQL 15/16 (streaming replication, PgBouncer, pgBackRest, Patroni), MariaDB 10.x/11.x (Galera, MaxScale, mariabackup), Redis, logical & physical replication, backup/restore drills

**Security testing** — SAST (SonarQube rules + taint analysis, Snyk Code), SCA (Snyk, Trivy with SBOM in CycloneDX), secret scanning, IaC misconfiguration, DAST (OWASP ZAP: baseline/full/API/authenticated, alert thresholds, scope files with expiry)

**Artifacts** — Nexus Repository 3: maven/npm/pypi/docker proxy caches, hosted releases, group ordering as a dependency-confusion control, deployment tokens, blob store compaction, export-based backups

**Object storage** — S3 silos on erasure-coded MinIO: site replication, ILM/object lock, KMS/SSE, bucket policies, presigned URLs, CSI/Velero/pgBackRest consumers

**Virtualisation** — Proxmox VE clusters (corosync/quorum/pmxcfs, HA + fencing, dual-ring links), Ceph (MON/MGR/OSD, CRUSH failure domains, pools), ZFS (mirrors/raidz, ARC, pvesr), NAS (NFS/iSCSI + multipath), PBS (chunked dedupe, verify, offsite sync)

## Design principles

1. **Reproducible or it didn't happen** — no hand-edited config on a host; if it isn't in git, it's a rumour.
2. **Instrument first** — metrics, logs and alerts ship with the service, not after the outage.
3. **Restore-tested backups** — an untested backup is a hope. Both database stacks ship drill scripts.
4. **Runbooks over heroics** — the fix is written down before it is needed twice.
5. **Gates fail closed** — a `shellcheck` warning, a Trivy `HIGH`, a failed rollout: the pipeline goes red.
6. **Boring on purpose** — official upstream images, explicit versions, no clever indirection.

## Layout

```
observability/         three stacks
  prometheus-stack/    metrics + Grafana + Loki + alerting
  zabbix/              SNMP, inventory, escalation
  elk-stack/           logs: data streams + ILM + Kibana
kubernetes/            kubeadm (build+explain) · kubespray (maintained) · manifests · addons
relational/            Postgres, MySQL, MariaDB, MSSQL: single-node + clustered + drills
nosql/                 Redis (cache/queue/session) + MongoDB (replica set), single-node + cluster
ci-templates/          GitLab CI components with convergence checks
proxmox/               PVE cluster + PBS concepts, configs, runbooks
object-storage/        object storage section
  silo/                S3-compatible, two sites, site replication
nexus/                 artifact repository: proxies, hosted, groups, CI wiring
helm/                 14 releases as values only, pinned + ordered (helmfile)
aws/                   account structure, SCPs, network module, state bootstrap
gcp/                   org policies, global VPC, workload identity federation
devsecops/             security as gates
  sast/                static: snyk, trivy, sonarqube + findings policy
  dast/                dynamic: owasp-zap, scope files, authorised-testing rules
  pipeline/            the reference CI graph (secrets → SCA → SAST → sign → DAST → policy)
  supply-chain/        SBOM, keyless signing, provenance
  policy/              Kyverno admission gates
  secrets/             gitleaks config, pre-commit, rotation playbook
  storage/             Ceph vs ZFS vs NAS, capacity math, storage runbooks
infrastructure-as-code/
  terraform/           VMs, disks, NICs, static IPs (OpenTofu)
  ansible/             hardening, Docker, Swarm, kubeadm prep, verification
docs/stack-matrix.md   per-stack definition of done
Makefile               convenience entry points (up/down/status/plan)
```

Each directory is a self-contained project: its own README, Makefile and runbooks. Everything
here is meant to be copied, cut down and pointed at a real environment — which is also why the
values are production-shaped rather than minimal, and why each file says what it assumes.

## Contact

- GitHub: [@poriyakhoshhemmat-design](https://github.com/poriyakhoshhemmat-design)
- Open to: platform engineering, SRE/DevOps contracts, infrastructure reviews

## License

MIT — see [LICENSE](LICENSE).
