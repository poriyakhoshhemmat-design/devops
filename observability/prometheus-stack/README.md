# prometheus-stack

Prometheus + Alertmanager + Grafana + Loki in one Compose project, with alerts and
dashboards that are wired up **before** the first incident, not after.

Part of the [`observability/`](../) section, next to [`../zabbix`](../zabbix) and
[`../elk-stack`](../elk-stack). Read [`../README.md`](../README.md) before choosing:
this stack is the metrics-first one, and it ships Loki because "logs in the same
Grafana pane as the metrics" is worth more than a second cluster to operate — unless
you actually need full-text search at scale, in which case the ELK stack is the right
answer and this Loki is the wrong one.

Everything here is file-based and version-controlled: no clicking around in the
Grafana UI, no hand-edited rule files on a box somewhere. `git log` is the
change history.

```
┌──────────────┐   scrape   ┌────────────┐   ┌───────────────┐
│ node/cadvisor│───────────>│ Prometheus │──>│ Alertmanager  │──> Slack / Telegram / webhook
│ blackbox     │            └─────┬──────┘   └───────────────┘
└──────────────┘                  │
                           ┌──────┴───────┐
                           │   Grafana    │<── Loki (logs from Docker via Promtail)
                           └──────────────┘
```

## Included

| Service | Image | Port | Purpose |
|---|---|---|---|
| Prometheus | `prom/prometheus:v2.53.0` | 9090 | metrics, rule evaluation |
| Alertmanager | `prom/alertmanager:v0.27.0` | 9093 | routing, grouping, inhibition |
| Grafana | `grafana/grafana:11.1.0` | 3000 | dashboards + log exploration |
| Loki | `grafana/loki:3.1.0` | 3100 | log storage (TSDB, filesystem) |
| Promtail | `grafana/promtail:3.1.0` | – | Docker log shipping |
| node-exporter | `prom/node-exporter:v1.8.1` | 9100 | host CPU/mem/disk/net |
| cadvisor | `gcr.io/cadvisor/cadvisor:v0.49.1` | 8080 | per-container metrics |
| blackbox-exporter | `prom/blackbox-exporter:v0.25.0` | 9115 | HTTP/TCP/ICMP/DNS probes |
| postgres-exporter | `prometheuscommunity/postgres-exporter:v0.15.0` | 9187 | DB metrics (`--profile db`) |

Alert rules: 8 host, 5 probe, 7 database. Recording rules for the USE method so
dashboards query stable series (`instance:node_cpu_utilisation:rate5m`) instead
of raw counters.

## Quick start

```bash
cd observability/prometheus-stack
make up            # creates .env from the example, renders alertmanager config, starts everything
open http://localhost:3000
```

`make up` will not start with the placeholder Grafana password — set
`GF_ADMIN_PASSWORD` and the webhook variables in `.env` first, then `make up`
again. Grafana boots with Prometheus, Loki and Alertmanager already registered
as datasources, and the **Node overview** dashboard already provisioned.

## Adding targets

Hosts and probes are file-based service discovery — edit the file, no restart:

```bash
# prometheus/targets/hosts.yml
- targets: ["10.0.0.21:9100"]
  labels:
    env: prod
    role: db
    site: dc1

make reload        # or wait 30s for the refresh cycle
```

`prometheus/targets/probes.yml` works the same way; the `module` label picks the
prober from `blackbox/blackbox.yml` (`http_2xx`, `http_post_2xx`, `tcp_connect`,
`icmp`, `dns_check`).

Every target carries `cluster` from `prometheus.yml` (`external_labels`), so one
Grafana can query several Prometheus instances later without collisions.

## Alert routing

1. Copy the template: `cp alertmanager/alertmanager.example.yml alertmanager/alertmanager.yml`
2. Fill `.env` (`SLACK_WEBHOOK_URL`, `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `WEBHOOK_URL`)
3. `make config` — `scripts/gen-alertmanager.sh` renders the real config, refuses to run with an empty variable, and chmods the result 600

Routing: `severity="critical"` → Slack + Telegram (10s group wait, 1h repeat);
everything else → webhook (5m group wait, 4h repeat). Two inhibition rules stop
the classic alert storms: a dead host silences its own CPU/disk warnings, and an
expired certificate silences "expiring soon".

## What to look at when it pages

`docs/runbook.md` has a section per alert: what it means, the three commands to
run first, and the usual causes. Alert annotations link straight to it via
`runbook_url`.

## Checking it

```
make up && make status
```

- `docker compose config -q` — the Compose model resolves
- `promtool check config` + `promtool check rules` — config and every rule file
- `python -m json.tool` — dashboards are valid JSON

CI runs the same target. Nothing reaches `main` that fails it.

## Operating notes

- **Retention**: Prometheus 15d / 20GB, Loki 336h — both in `.env`.
- **Disk**: `prometheus_data` and `loki_data` grow monotonically. `DiskWillFillIn24Hours` fires before you run out.
- **Reload after rule edits**: `make reload` (Prometheus was started with `--web.enable-lifecycle`).
- **Backups**: `make backup` asks Prometheus for a TSDB snapshot; copy it out of the container. Grafana dashboards are disposable — they live in git.
- **Scaling out**: Loki and Prometheus hold state. To split them, move the services to their own hosts and repoint the datasource URLs in `grafana/provisioning/datasources/datasources.yml`.

## Layout

```
prometheus/   prometheus.yml · rules/ (host, blackbox, database, recording) · targets/ (file_sd)
alertmanager/ example config + rendered config (gitignored)
grafana/      provisioning (datasources, dashboard loader) · dashboards/
loki/         single-binary config, TSDB schema v13, 14d retention
promtail/     Docker service discovery + probe-noise drop stage
blackbox/     prober modules
scripts/      gen-alertmanager.sh
docs/         runbook.md
```

## License

MIT
