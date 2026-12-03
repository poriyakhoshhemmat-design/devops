# Stack matrix — what a "set up" actually includes

Concrete checklists behind each line of the profile. Useful as a scope
document for engagements and as my own definition of done.

**This is a menu, not a target architecture.** Each section lists what a competent setup
covers *for that choice*. You do not do all of them at once, and several are mutually
exclusive by design:

| If you pick | You do not also build |
|---|---|
| Kubernetes | the Swarm services in "Containers" — Swarm and Kubernetes are two answers to the same question |
| PostgreSQL | the MariaDB Galera cluster — unless a second application genuinely needs MariaDB |
| Compose/Compose+Swarm on a VM | ingress-nginx + cert-manager (Nginx on the host covers TLS), Helm releases, `kubectl drain` playbooks |
| Zabbix only | Prometheus recording rules and SLO alerts — although host metrics and service metrics cover different things, one stack is often enough |
| ELK for logs | Loki + Promtail as well; pick one log store per data class |

The decision table in the root [README](../README.md#architecture) is the short version:
orchestration, data, observability, secrets and ingress each have two options, and a project
chooses one per layer.

## Linux & networking

- Base hardening: SSH keys only, no root login, sudoers policy, unattended upgrades, sysctl/kernel tuning, swap & THP decisions
- systemd: custom units, timers instead of cron where possible, journald retention, resource limits (`MemoryMax`, `CPUQuota`)
- Firewalling: default-deny ingress, explicit service rules, per-host nftables sets, fail2ban jails
- Networking: static addressing, VLAN segmentation, inter-VLAN routing, NAT/masquerade, DNS (internal zone + forwarders), MTU/PMTUD troubleshooting, tcpdump/ss/iptables-conntrack debugging
- Edge: Nginx/Traefik vhosts, upstream healthchecks, rate limiting, gzip/brotli, HTTP/2, automated Let's Encrypt with renewal hooks
- TLS hygiene: cert inventory, expiry monitoring, cipher policy, internal CA where needed

## Containers

- Images: multi-stage builds, pinned digests, non-root user, read-only rootfs where feasible, small base (alpine/distroless), `HEALTHCHECK`
- Compose: per-stack `.env`, networks per project, named volumes, restart policies, log driver limits
- Swarm: services with `update_config` (rolling, parallelism, delay, failure action), `rollback_config`, docker secrets for credentials, placement constraints, overlay networks + encryption, node labels/availability for maintenance
- Registry: Harbor or GitLab Registry with retention policy and image scanning

## Kubernetes

- Bootstrap: kubeadm or k3s, HA control plane with stacked etcd, CNI choice justified (Calico/Cilium/Flannel), kubelet resource reservations
- Workloads: Deployments with probes (liveness/readiness/startup), resource requests/limits, PodDisruptionBudgets, StatefulSets with volume templates
- Ingress & TLS: ingress-nginx or Traefik, cert-manager with real ACME, per-namespace NetworkPolicies
- Autoscaling: HPA on real signals, cluster autoscaler/VPA where it makes sense
- Ops: namespaces + RBAC per team, quotas & LimitRanges, Helm charts versioned in git, `kubectl drain` maintenance playbook, upgrade path documented

## GitLab CI/CD

- Pipeline shape: `validate → build → test → security scan → package → deploy (staging) → manual gate → deploy (prod)`
- Caching & artifacts tuned so a cold run is not 20 minutes
- `rules:`-driven jobs (no legacy `only/except`), protected branches + envs, masked/protected variables
- Container builds with BuildKit cache, image tagging by commit SHA + semver, registry cleanup
- Deploy strategies: rolling for Swarm, `kubectl rollout` with `--wait` and automatic rollback on failed readiness; blue/green behind proxy switch for VM-based services
- Reusable components/templates so every repo inherits the same gates

## Monitoring & logging

- Prometheus: scrape config by service discovery or static targets, recording rules for expensive queries, retention vs. disk budget, remote-write/Thanos when history matters
- Exporters: node, blackbox (HTTP/TCP/ICMP), postgres_exporter, mysqld_exporter, cAdvisor, nginx/traefik metrics
- Alertmanager: routing by severity, inhibition rules, silences, real receivers (email/Slack/Telegram/webhook) with tested delivery
- Alerts worth having: target down, node disk/CPU/memory pressure, certificate expiry, replication lag, backup age, 5xx rate, queue depth, SLO burn rate
- Grafana: USE dashboards for hosts, RED for services, per-cluster DB dashboards, provisioning-as-code (datasources + dashboards in git)
- Logs: Loki + Promtail (labels kept low-cardinality) or Elasticsearch + Logstash/Fluent Bit + Kibana with ILM policies and index templates
- Retention & cardinality: explicit budgets, dropped noisy labels, measured cost of every new series

## PostgreSQL clusters

- Primary/standby with streaming replication, `synchronous_commit` tuned to the durability requirement
- Failover: Patroni or manual promotion runbook; PgBouncer in front, connection limits per app
- Backups: pgBackRest full + incremental, WAL archiving, offsite copy, restore rehearsal on a schedule
- Maintenance: autovacuum tuning, bloat monitoring, slow-query logging (pg_stat_statements), major-version upgrade plan with `pg_upgrade`

## MariaDB clusters

- Galera 3-node multi-master with `wsrep` health checks, SST method chosen (mariabackup), quorum/garbd handling for 2-node sites
- Proxy layer: MaxScale or HAProxy with health checks and read/write splitting
- Backups: mariabackup full + incremental, binlog retention, restore drills
- Monitoring: wsrep_cluster_status, flow control pauses, replication/queue metrics, slow query log

## Reliability

- Runbooks per service: start/stop, backup, restore, failover, upgrade, incident triage
- Change log and rollback path for every deploy
- Capacity review cadence: disk, memory, connections, series count
- Postmortems: timeline, contributing factors, action items with owners
