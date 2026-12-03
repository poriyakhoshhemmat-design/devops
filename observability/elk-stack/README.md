# elk-stack — logs you can search, and keep

Elasticsearch + Logstash + Kibana, with Beats shipping from the hosts. This is the
stack for one question Prometheus and Zabbix both refuse: **"what exactly happened in
that request at 03:14, and show me every line that mentions order 1042."**

```
 hosts ──filebeat──▶ logstash :5044 ──▶ elasticsearch :9200 ──▶ kibana :5601
                     (parse, ECS)         (data streams + ILM)
```

## When ELK is the right answer (and when it is not)

| Need | ELK | Better alternative |
|---|---|---|
| full-text search across app logs, per field | ✅ | — |
| 90-day retention with a hot/warm/delete lifecycle | ✅ ILM | Loki (cheaper, no full-text) |
| audit trail for compliance ("who changed what, when") | ✅ immutable + snapshots | — |
| "just tail my container output next to the CPU graph" | overkill | **Loki** in `../prometheus-stack` |
| high-cardinality metrics | ❌ wrong tool (and it will die) | Prometheus |
| sub-second queries over 10 TB | needs sizing discipline | Elastic Cloud / OpenSearch managed |

The trap that sinks ELK projects: pointing every noisy debug stream at it. A single
service logging 200 lines/s of DEBUG produces ~500 GB/month. Retention × ingestion rate
is the whole cost model — decide it before the first index template.

## Quick start

```bash
cp .env.example .env            # ELASTIC_PASSWORD, KIBANA_PASSWORD (both required)
make up                         # ES + Kibana + Logstash + Filebeat
make security                   # sets the kibana_system password (ES 8.x needs it)
open http://localhost:5601      # elastic / $ELASTIC_PASSWORD
make status                     # cluster health, shard state, ILM, disk watermark
```

ES 8.x ships with security **on** and TLS **on**. This lab stack keeps security on but
disables HTTP TLS so `curl` works simply; `docs/04-security.md` has the TLS version and
why you must not run the lab setting in production.

## Contents

| Path | What |
|---|---|
| [`docs/01-architecture.md`](docs/01-architecture.md) | node roles, JVM heap, shards vs replicas, why one node is not a cluster, the memory-lock requirement |
| [`docs/02-indices-and-ilm.md`](docs/02-indices-and-ilm.md) | data streams, index templates, shard maths, ILM hot→warm→cold→delete, rollover |
| [`docs/03-ingest.md`](docs/03-ingest.md) | Beats vs Logstash vs ingest pipelines, grok vs dissect, ECS, backpressure, buffering |
| [`docs/04-security.md`](docs/04-security.md) | enrolment, TLS, built-in users, roles, API keys, Kibana spaces, snapshot repository credentials |
| `config/` | compose, `elasticsearch.yml`, logstash pipeline, `filebeat.yml`, ILM policy, index template |
| `scripts/` | `health.sh` (the 8 checks that matter), `snapshot.sh` (register + snapshot + verify), `setup-security.sh` |
| `runbooks/` | red cluster, disk watermark, snapshot/restore |

## The five numbers that decide whether this survives

| Number | Rule | Why |
|---|---|---|
| **heap** | ≤ 50% of RAM, ≤ 31 GB, `-Xms` = `-Xmx` | above 31 GB the JVM loses compressed oops and you lose ~20% performance |
| **shard size** | 10–50 GB per primary shard | tens of thousands of small shards cost more than the data |
| **shards per GB of heap** | ≤ 20 | the cluster state lives in heap; this is the real limit |
| **disk watermark** | low 85% / high 90% / flood 95% | at flood stage indices go read-only — writes fail loudly |
| **ingestion rate** | decide before retention | `GB/day × retention days` is the disk bill, not a preference |

Retention and shard counts are in `config/ilm/app-logs-policy.json`; the reasoning is
in `docs/02-indices-and-ilm.md`.

## Beats vs Logstash: pick one place to parse

```
filebeat ──(raw lines)──▶ logstash ──(parsed, ECS)──▶ elasticsearch
filebeat ──(parsed by processors)──────────────────▶ elasticsearch
```

| Topology | Use when |
|---|---|
| beats → logstash → ES | parsing is complex (grok, multiple formats), or you need a buffer between ship and store |
| beats → ES (ingest pipeline) | simple parsing, fewer moving parts, lower CPU on a dedicated Logstash host |
| logstash only | apps can speak to it over TCP/syslog directly (network gear, syslog) |

This stack ships the first topology, because it is the one that survives a log format
change: the pipeline is one file in git, and Filebeat stays dumb.

## What has not been run

The stack has **never been started**: `docker.elastic.co` is unreachable from the environment
this was written in (TCP timeout on 34.56.16.77:443), so no image could be pulled. Everything
below the config is review, not observation.

What that means in practice: the ILM policy, the index template and the pipeline are written
from the documented field names, and the first thing to check on a real host is whether
Filebeat's ECS mapping produces the field names the pipeline expects — that is where a
copy-pasted config usually breaks, and it breaks silently, into a `_grokparsefailure` tag
nobody is alerting on.

## Licence

Elasticsearch/Kibana/Logstash: Elastic License 2.0 / SSPL (dual). Free to self-host,
including security; managed offerings and some features are paid. If that licence is a
problem, OpenSearch is the API-compatible fork — the compose and ILM files here are
within a few environment variables of working there.
