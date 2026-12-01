# zabbix — the monitoring system that owns the network

Zabbix is a **monitoring system**, not a metrics database. It knows about hosts as
first-class objects (inventory, groups, interfaces, maintenance windows), it ships
100+ templates that actually work, it speaks SNMP natively, and it pages people with
escalations. That is the job Prometheus refuses to do, and pretending Prometheus can
do it is how you end up writing SNMP exporters by hand for 40 switches.

```
   agent (passive 10050 / active 10051)  ┐
   SNMP v2c/v3 poll                     ├──▶ zabbix-server ──▶ PostgreSQL (history, trends, config)
   trapper (sender)                     │         │
   proxy (remote site)                  ┘         ├──▶ zabbix-web (nginx+php) :8080
                                                  └──▶ media types ──▶ Alertmanager / email / Telegram
```

## When this is the right stack

| Situation | Zabbix | Prometheus |
|---|---|---|
| 40 Cisco/Huawei switches, UPS, PDUs, printers | ✅ SNMPv3 + ready templates | painful (snmp_exporter generator, no inventory) |
| 200 Linux VMs, "is it up, is the disk filling, who is on call" | ✅ agent + templates + escalation | ✅ but you write every rule |
| Kubernetes, microservices, SLOs on request latency | ❌ wrong model (no labels/cardinality) | ✅ |
| Windows estate, VMware, AD auth | ✅ | ❌ |
| "who acknowledged this alert and when" | ✅ built in (ack, escalation, audit log) | ❌ (Alertmanager has silence, not workflow) |
| remote site with flaky WAN | ✅ **proxy** buffers locally and forwards | ❌ (remote_write + a second Prometheus) |

The pattern that works in this repository: **Zabbix monitors infrastructure it
excels at (SNMP, hardware, availability, on-call escalation); Prometheus monitors
services and SLOs.** Both feed one router — see
[`docs/04-alerting-and-escalation.md`](docs/04-alerting-and-escalation.md).

## Quick start

```bash
cp .env.example .env      # DB password + ZBX_SERVER_NAME
make up                   # postgres + server + web + one agent
open http://localhost:8080    # Admin / zabbix (change it immediately)
make status               # container health + server version + queue
```

`make validate` runs the offline checks (compose model, server config, template
YAML, shellcheck) without pulling a single image.

## Contents

| Path | What |
|---|---|
| [`docs/01-architecture.md`](docs/01-architecture.md) | server / web / DB / proxy / agent, ports, active vs passive checks, the value cache, why the DB is the bottleneck |
| [`docs/02-templates-and-items.md`](docs/02-templates-and-items.md) | items, triggers, dependent items, low-level discovery, tags, agent2 keys, naming rules |
| [`docs/03-snmp-and-network.md`](docs/03-snmp-and-network.md) | SNMPv3 setup, interface polling, traps, discovery, onboarding 40 switches without 40 manual hosts |
| [`docs/04-alerting-and-escalation.md`](docs/04-alerting-and-escalation.md) | triggers → actions → escalations, maintenance windows, media types into Alertmanager, flap detection |
| `config/` | compose stack, tuned `zabbix_server.conf`, `zabbix_agent2.conf` |
| `scripts/` | `api-onboard.sh` (idempotent host onboarding), `audit.sh` (unsupported items, queue, agents down) |
| `runbooks/` | agent not reporting, queue backlog / server overload |

## The four numbers that decide whether Zabbix survives

| Knob | Here | What happens if it is wrong |
|---|---|---|
| `CacheSize` | 64M | config cache thrash: "Zabbix server is not running" with a healthy process, because it cannot hold hosts/items |
| `ValueCacheSize` | 128M | triggers evaluate against missing history → alerts flap or never fire |
| `HistoryCacheSize` | 64M | history writes stall, the queue grows without bound |
| housekeeping (history/trends retention per item) | 90 d history / 365 d trends | the DB grows forever; the classic Zabbix outage is "disk full on the Postgres volume" |

Zabbix's own monitoring of itself is the first thing to enable: `zabbix.` internal
items plus the "Zabbix server" template. A server that cannot keep up is silent
otherwise — it just stops updating graphs, and everyone assumes the host is fine.

## Database: the real constraint

| Deployment | DB | Note |
|---|---|---|
| ≤ 500 hosts | PostgreSQL 16 (this stack) | simplest; keep it on local SSD |
| 500–2000 hosts, high NVPS | PostgreSQL + **TimescaleDB** | hypertables for history, compression, retention by policy |
| > 2000 NVPS | TimescaleDB or partitioned MySQL, separate DB host | the write path (new values/s) is the limit, not CPU |

NVPS (new values per second) is the number to compute before sizing: items ×
interval. 5000 items at 60 s = 83 NVPS; 2000 items at 1 s = 2000 NVPS. The server
tells you the real figure in *Reports → System information*.

## Alerting into one router

Zabbix's media types are where duplicate paging is born. The convention here:

| Source | Goes to | Via |
|---|---|---|
| Prometheus rule | Alertmanager | native |
| Zabbix trigger (severity ≥ High) | Alertmanager | a **webhook media type** posting to `/api/v2/alerts` |
| Zabbix trigger (< High) | Zabbix dashboard + daily digest | no page |

That keeps one dedupe/inhibit/silence model in Alertmanager while Zabbix still owns
the trigger logic and the acknowledgement workflow it is good at. The webhook body
and the label mapping (`alertname=zabbix:<trigger>`, `severity`, `instance`) are in
`docs/04-alerting-and-escalation.md`.

## Verification status

| Check | Status |
|---|---|
| `docker compose config` (all four services) | passing |
| `zabbix_server.conf` keys checked against Zabbix 7.0's documented set | passing |
| template/host onboarding YAML + scripts | shellcheck clean |
| Containers started | **not executed** — Docker Hub is unreachable from the authoring environment (`registry-1.docker.io` → 403), and the Zabbix images are only published there. `make status` is the first command to run on a real host. |

This is exactly why `scripts/audit.sh` exists: the first thing after `make up` is the
thing that tells you whether the server, the queue and the agents are actually well.

## Licence

Zabbix is AGPL-3.0 — free, including the enterprise-looking features (escalations,
proxies, SNMP, LDAP/SAML). There is no per-host licence, which is a large part of why
it is still the default for network-heavy estates.
