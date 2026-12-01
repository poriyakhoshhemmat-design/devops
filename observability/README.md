# observability — three stacks, three different questions

Three separate stacks live here. They overlap on purpose and they disagree about
*how* to collect data; picking the wrong one costs you a year of maintenance, not a
performance tweak.

```
observability/
├── prometheus-stack/   pull-based metrics, PromQL, Grafana, Alertmanager, Loki
├── zabbix/             agent/SNMP-based monitoring, templates, escalation, network gear
└── elk-stack/          log shipping, full-text search, audit retention
```

| | prometheus-stack | zabbix | elk-stack |
|---|---|---|---|
| **Answers** | "what is the rate, latency, saturation of my services?" | "is this host/switch/database up, and who gets paged?" | "what exactly happened in that request at 03:14?" |
| **Model** | pull (scrape) | push from agent / poll by server | push (beats → logstash → ES) |
| **Storage** | local TSDB, 15 d default | RDBMS (MySQL/Postgres) + history tables | Elasticsearch, ILM hot→warm→delete |
| **Query** | PromQL | item history, trends, triggers | KQL/DSL, full-text, aggregations |
| **Strength** | cardinality, PromQL joins, k8s-native, alerting rules as code | 100+ ready templates, SNMP/network devices, host inventory, maintenance windows, proxy for remote sites | full-text, per-field search, long retention, audit, non-Grafana consumers (SIEM, compliance) |
| **Weakness** | no built-in host inventory; SNMP is painful; long retention is expensive | RDBMS write amplification at high item counts; dashboards are dated; no log search | heavy (JVM heap, shards, ILM discipline); terrible for high-cardinality metrics |
| **Cost of running it** | one 4 GB VM | one 4 GB VM + DB | 8–16 GB RAM realistic, 2 nodes to be safe |
| **Default here for** | service and host metrics, SLO alerting | network devices, printer/PDU/UPS, Windows estate, on-call escalation | logs, audit trail, incident forensics |

## You probably need two of the three

Not all three. The combination that works for most infrastructure teams:

| Team looks like | Run |
|---|---|
| Linux fleet + k8s, no network gear | prometheus-stack only (plus Loki for logs) |
| network switches, UPS, printers, VMware, a Windows estate | prometheus-stack **+** zabbix (Zabbix owns SNMP and inventory) |
| regulated, needs 1-year log retention and search | prometheus-stack **+** elk-stack |
| all of the above | all three, with the rules below |

The failure mode to avoid is **the same data in two places**: an agent that ships
metrics to Prometheus *and* items to Zabbix, or a log file tailed by both Loki and
Filebeat. You then have two dashboards that disagree, two retention policies, and
no single answer during an incident.

## Overlap policy (the rule that makes three stacks survivable)

| Data | One owner | Why |
|---|---|---|
| service metrics (RED/USE), SLOs | prometheus-stack | PromQL is the language your runbooks use |
| host availability, SNMP, hardware, inventory | zabbix | templates + escalation + maintenance windows already built |
| application logs, audit, security events | elk-stack | search across fields, retention measured in months |
| "just tail my container logs next to the graph" | prometheus-stack's Loki | cheap, 30-day, label-based — **do not also send these to ELK** |
| alert routing | one place (Alertmanager *or* Zabbix) | two pagers means two people wake up for one incident |

Alerting deserves the emphasis: if Prometheus and Zabbix both page, you will get
duplicate pages, then people will silence both, and the next real incident is missed.
This repository's convention: **Prometheus alerts services, Zabbix alerts
infrastructure it owns (network, hardware, SNMP), Alertmanager is the single router**
— Zabbix media types post into it. See `zabbix/docs/04-alerting-and-escalation.md`.

## Shared conventions across all three

| Convention | Value | Where it bites |
|---|---|---|
| naming | `env`, `role`, `site`, `service` as labels/tags | a dashboard that groups by `instance` alone breaks on the next deploy |
| time | UTC in storage, Asia/Tehran in display | two stacks in two timezones makes correlating logs and metrics a manual chore |
| retention | 15 d metrics, 30 d logs hot, 90 d warm, 1 y audit | retention is a disk budget decision, not a preference |
| NTP | chrony on every node | 3 s of clock skew makes every correlation lie |
| no PII in labels/tags | ever | a label with a user id is an unbounded cardinality bomb |
| config in git | all three | "who changed the threshold" must be `git log`, not `docker inspect` |

## Ports

| Stack | Ports |
|---|---|
| prometheus-stack | 9090 Prometheus, 9093 Alertmanager, 3000 Grafana, 3100 Loki, 9115 blackbox |
| zabbix | 8080 web (behind nginx), 10051 server trapper, 10050 agent |
| elk-stack | 9200 Elasticsearch, 5601 Kibana, 5044 Beats→Logstash, 9600 Logstash API |

## Verify each without deploying it

```bash
cd observability/prometheus-stack && make validate   # compose + promtool (config + 20 rules) + dashboard JSON
cd observability/zabbix         && make validate     # compose + templates YAML + shellcheck
cd observability/elk-stack      && make validate     # compose + ILM/templates JSON + pipeline + shellcheck
```

Each stack's README has a **verification status** table stating exactly what was
executed and what was only validated statically. Docker Hub and `docker.elastic.co`
are unreachable from the authoring environment, so no container here was started —
the honest statement beats a screenshot of an invented cluster.

## Sizing, in one table (single site, ≤ 200 hosts)

| Stack | vCPU | RAM | Disk |
|---|---|---|---|
| prometheus-stack | 2 | 4 GB | 100 GB SSD (15 d of 200 hosts at 15 s) |
| zabbix (server + web + DB) | 2 | 4 GB | 100 GB SSD (housekeeping keeps history bounded) |
| elk-stack | 4 | 8–16 GB | 200 GB SSD (30 d hot) + 1 TB HDD warm tier |

Below those numbers the stacks run but you will be tuning instead of building.
