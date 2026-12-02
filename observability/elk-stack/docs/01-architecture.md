# 01 — architecture: what each process does, and what limits it

```
   hosts                      ┌──────────────┐
   filebeat ────5044─────────▶│   logstash   │  parse → ECS → route
   (container logs)           │  pq on disk  │
                              └──────┬───────┘
                                     │ HTTP bulk
                              ┌──────▼───────┐        ┌──────────┐
                              │elasticsearch │◀───────│  kibana  │◀── browser :5601
                              │ data streams │  9200  │  saved   │
                              │   + ILM      │        │ objects  │
                              └──────┬───────┘        └──────────┘
                                     │
                            snapshots volume (NOT the data volume)
```

## Component roles — and the one thing that breaks each

| Process | Job | Fails as |
|---|---|---|
| **Filebeat** | read files, add metadata, forward | registry lost → re-ships everything (looks like a 10x spike) |
| **Logstash** | parse, normalise, buffer | pipeline error → documents tagged and shipped unparsed (good) or dropped (bad) |
| **Elasticsearch** | store, index, search | yellow/red cluster, read-only indices, rejected bulk requests |
| **Kibana** | read ES, hold saved objects | `kibana_system` auth failure → the UI is blank with no obvious error |

Two rules that prevent most of the surprises:

1. **Kibana keeps its state in Elasticsearch**, not in a volume. Dashboards are saved
   objects in `.kibana*` indices — so a snapshot restores your dashboards, and
   deleting those indices loses them. "Restore ES but keep new dashboards" is not a
   thing.
2. **Kibana is not the superuser.** It authenticates as `kibana_system` (a service
   account with fixed, minimal privileges). The compose file requires
   `KIBANA_PASSWORD`, and `../scripts/bootstrap.sh` sets it via the API — because setting
   the password in the environment does *not* change the built-in user's password.

## Shards, replicas, and why one node is not a cluster

| Concept | Meaning | Here |
|---|---|---|
| **primary shard** | an index's unit of storage; fixed at creation | 1 per backing index |
| **replica** | a copy, on a *different* node | **0** — a single node cannot host one |
| **backing index** | one physical index behind a data stream | `.ds-logs-app-lab-2026.12.01-000001` |
| **data stream** | a logical name that appends and rolls over | `logs-app-lab` |

A single node with `number_of_replicas: 1` reports **yellow** forever: the replica is
unassigned because there is nowhere to put it. Teams then normalise "yellow is fine",
and stop noticing the day it stays yellow for a real reason. Hence replicas 0 here, and
a two-node minimum before you raise it (see `../README.md` sizing).

## Memory: the two numbers that cause 90% of ELK incidents

| Setting | Rule | What happens otherwise |
|---|---|---|
| **JVM heap** (`-Xms` = `-Xmx`) | ≤ 50% of RAM, **≤ 31 GB** | above 31 GB the JVM drops compressed oops: ~20% slower with the same data; a growing heap also triggers full GC pauses that look like a hung cluster |
| **OS page cache** | the other 50% | ES reads index files with `mmap`; without page cache every query is disk I/O |

`bootstrap.memory_lock: true` plus a real `memlock` ulimit is not optional: a swapped
heap produces 30-second GC pauses, node disconnects, and a red cluster while every
dashboard shows idle CPU.

## Disk watermarks — the failure everyone meets once

| Stage | Default | Behaviour |
|---|---|---|
| low | 85% | stop allocating new shards here |
| high | 90% | relocate shards *away* from here |
| **flood** | **95%** | **every index on the node becomes read-only** |

Flood stage is a safety valve, not an error: writes fail loudly (`index is read-only /
blocked by: [FORBIDDEN/8/index write (api)]`) so data is not lost to a full disk.
Recovery is in [`../runbooks/disk-watermark.md`](../runbooks/disk-watermark.md) and is
a two-step: clear the read-only block, then free space before the block returns.

## Network and ports

| Port | Who | Notes |
|---|---|---|
| 9200 | clients → ES | bound to loopback here; TLS + auth in production |
| 9300 | node ↔ node transport | irrelevant on one node, required for a cluster |
| 5601 | browser → Kibana | put nginx + TLS in front |
| 5044 | beats → Logstash | compression on (level 3) |
| 9600 | monitoring → Logstash API | health and pipeline metrics |

## What a real (2+ node) cluster adds

| Concern | Single node | Cluster |
|---|---|---|
| availability | none: the node is the SPOF | replicas + `discovery.seed_hosts` |
| master election | n/a (`discovery.type: single-node`) | 3 dedicated master-eligible nodes, quorum 2 |
| shard allocation | everything local | awareness attributes (`zone`, `site`) so a replica never sits with its primary |
| upgrades | downtime | rolling restart, one node at a time, wait for green between |
| split brain | impossible | possible if `minimum_master_nodes` is wrong — the classic outage |

The honest position for this repository: one node is a **lab/production-small** design,
and the moment logs matter to the business, add the second node before adding retention.
