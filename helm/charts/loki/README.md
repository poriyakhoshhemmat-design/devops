# loki

**Chart:** `grafana/loki` 6.24.0, **SingleBinary** mode, filesystem storage.

## Why Loki and not ELK here

| | Loki | ELK |
|---|---|---|
| cost per GB | ~10x cheaper (indexes labels, not text) | full inverted index |
| query | label selectors + LogQL grep | full-text, any field, any time |
| fit | "show me the logs for this pod around this spike" — next to the graph | audit, forensics, non-Grafana consumers |

`devsecops`/ELK is the other choice and this repo has both on purpose. **Pick one per
data class** — the failure mode is shipping the same lines to both.

## Non-defaults that matter

| Value | Why |
|---|---|
| `deploymentMode: SingleBinary` + `replicas: 1` | filesystem storage cannot be shared; >1 writer corrupts the index |
| `compactor.retention_enabled: true` | `retention_period` is inert without the compactor: the store grows forever |
| `reject_old_samples_max_age: 168h` | a host with a broken clock cannot inject year-old lines and blow up the index |
| `max_query_series: 500` | a query returning 100k series takes the querier down and looks like "Loki is slow" |
| `pattern_ingester` | field extraction without a Logstash-style pipeline |

## Where this stops being enough

- **> ~50 GB/day or > 30 days retention** → switch to `microservices` mode with an S3
  backend (`object-storage/silo`). Filesystem + SingleBinary is a hard ceiling, not a
  preference.
- **Multiple teams** → `auth_enabled: true` and per-tenant limits; otherwise one noisy
  tenant is everyone's ingestion error.
- **HA** → 2+ writers require object storage. There is no HA filesystem Loki.

## Verify

```bash
kubectl -n monitoring get pods -l app.kubernetes.io/name=loki
kubectl -n monitoring port-forward svc/loki-gateway 3100:80 &
curl -s localhost:3100/ready                     # "ready"
curl -s localhost:3100/metrics | grep -E 'loki_ingester_streams_created_total'
# then in Grafana: Explore → Loki → {namespace="shop"} — an empty result means the
# promtail/Alloy client is not shipping, not that logging is broken
```
