# 03 — ingest: beats, logstash, ingest pipelines

The pipeline is where an ELK stack either stays maintainable or becomes a folder of
undocumented grok patterns that nobody dares change.

## Who parses what — the decision

| Stage | Best at | Cost |
|---|---|---|
| **Filebeat** | reading files, adding metadata (host, container, tags), light processors | tiny; runs on every host, so keep it dumb |
| **Logstash** | complex parsing (grok, multiple formats), enrichment (DB lookups), routing to multiple outputs | JVM, ~1 GB RAM, a pipeline file per format |
| **Ingest pipeline (ES)** | simple, per-index processing: `set`, `rename`, `date`, `geoip`, `script` | runs inside ES on the coordinating node — free CPU-wise until it is not |

The rule used here: **Filebeat ships raw, Logstash parses, ES stores.** A log format
change is then one file in git (`../config/logstash/pipeline/app.conf`), not a redeploy of
an agent across 200 hosts. When there is no Logstash (small deployment), the same
parsing moves into an ingest pipeline — the discipline is identical, the location is not.

## The two parse paths in this repository

```
line starts with {  ──▶ json filter ──▶ promote ECS fields ──▶ drop the sub-object
otherwise           ──▶ grok (nginx/apache) ──▶ date filter ──▶ keep raw message
either              ──▶ event.dataset, ecs.version tags ──▶ elasticsearch data stream
```

Why two paths, evaluated per line: a JSON application log run through ~30 grok patterns
costs 100x the CPU of `json {}`, and an unstructured access log run through `json {}`
always fails. Per-line branching is the cheapest correct thing.

## ECS in one paragraph

Elastic Common Schema is a naming convention (`log.level`, `http.response.status_code`,
`service.name`, `source.ip`, `event.dataset`). It matters because every prebuilt Kibana
view, every alert rule, and every future query assumes it: enforcing ECS at ingest means
you never write `status_code OR http_status OR response.status` again. The pipeline
rejects nothing for being non-ECS, but it *promotes* the fields that matter into ECS
names, and the index template maps them.

## Failure handling — the part that decides whether logs are trustworthy

| Situation | What happens | Why that is right |
|---|---|---|
| a line fails to parse | tagged `_grokparsefailure`, raw `message` preserved, document still indexed | the line you need during an incident is usually the weird one |
| ES is down / rejecting | Logstash blocks on backpressure, persistent queue holds data on disk | a restart must not lose logs; the alternative is a silent gap |
| queue fills up | Filebeat stops reading (backpressure into the harvester) | dropping at the edge is worse than lagging at the edge |
| a document is malformed for the mapping | `ignore_malformed: true` on the template drops the *field*, keeps the document | losing one field beats losing the whole event |
| a field name explodes | `total_fields.limit: 2000` → new fields rejected after that | an unbounded mapping is a cluster-killer |

The persistent queue (`QUEUE_TYPE=persisted`, 1 GB in compose) is what turns "Logstash
restarted" from data loss into a delay. It is not free: it adds fsync per batch, so a
lab with no durability requirement can use the in-memory queue and get more throughput.

## Grok vs dissect vs json

| Parser | Speed | Use when |
|---|---|---|
| `json` | fastest | the app emits JSON (most modern apps) |
| `dissect` | ~2x grok, no regex | fixed format, single delimiters (nginx, most syslog) |
| `grok` | slowest, most flexible | variable formats, multiple fallbacks |
| ingest `grok` on ES | same as logstash grok | small deployment, no Logstash |

If a high-volume pipeline is CPU-bound, replacing the access-log grok with `dissect`
is usually a 40–60% cut for the same output.

## Backpressure, in numbers

```
Filebeat  ── 2048 events in memory ──▶  Logstash  ── 1 GB persistent queue ──▶  ES
             (flush 512 / 5s)                        (blocks when full)
```

The chain blocks from the right: when ES rejects (`429 too_many_requests` from the write
thread pool), Logstash retries and the queue fills, Filebeat stops reading, and the
filesystem buffer grows. **Nothing is dropped anywhere** — which is exactly the
property to want, and the reason disk on the Logstash host must be sized for the
longest plausible ES outage, including the one that happens during an upgrade.

## Multi-line logs (stack traces)

A Java/Python stack trace split across 30 lines becomes 30 documents unless the shipper
joins them. Two options:

| Where | How |
|---|---|
| Filebeat | `multiline` parser (regex on timestamp at line start) — deprecated in favour of the container parser, still the only option for plain files |
| Application | log JSON with the trace in one field (best: no parsing at all) |

The right answer is the last one: a structured log line with an embedded stack trace
costs nothing to ship and cannot be mis-joined.

## Field naming discipline

| Rule | Result |
|---|---|
| promote what you query, keep the rest nested | `app` object removed after promotion; index stays narrow |
| never index high-cardinality text | `url.original` as keyword with `ignore_above: 2048` — full URLs are unbounded strings |
| one data stream per class (`logs-app`, `logs-nginx`, `logs-audit`) | retention and permissions differ per class |
| `event.dataset` always set | Kibana's data view can filter by dataset instead of index pattern guesswork |

## When to stop using Logstash

| Signal | Action |
|---|---|
| CPU pegged in the grok filters | move hot formats to `dissect` or to an ingest pipeline |
| one pipeline, one worker, one format | an ingest pipeline in ES removes a whole JVM |
| logs from network gear over syslog | keep Logstash: it speaks syslog/beats/tcp natively |
| "we need a buffer between ship and store" | that is exactly what the persistent queue is for |
