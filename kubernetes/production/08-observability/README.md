# 08 — observability: the four signals, and alerts that fire on user pain

A workload is not "monitored" because a `ServiceMonitor` exists. It is monitored when
four things are true: a scrape target exists and is `up`, the metrics answer the four
golden signals, an SLO exists, and the alerts are derived from **error budget burn**
rather than from CPU thresholds.

## The golden signals, mapped to concrete metrics

| Signal | Metric | Alert when |
|---|---|---|
| **latency** | `http_request_duration_seconds_bucket` | p99 above the SLO for 5 min, sustained |
| **traffic** | `http_requests_total` rate | (capacity signal; alert on sharp *drops*, not rises) |
| **errors** | `http_requests_total{code=~"5.."}` / total | error ratio burns the budget faster than allowed |
| **saturation** | `container_cpu_usage` vs requests, queue depth | saturation alerts are causes; prefer symptoms |

The rule this repository follows: **page on symptoms (latency, errors), ticket on
causes (CPU, memory, disk).** A CPU alert at 80% pages someone for a machine doing its
job; a latency alert pages for a user who cannot complete a checkout.

## The two SLO alerts in `observability.yaml`

Multi-window, multi-burn-rate (the Google SRE workbook shape), because a single
threshold is wrong in both directions:

| Window | Burn rate | Meaning | Action |
|---|---|---|---|
| 1 h + 5 min | 14.4x | 2% of the month's budget gone in an hour | page immediately |
| 6 h + 30 min | 6x | 5% gone in six hours | page (or ticket, per team) |
| 3 d + 6 h | 1x | burning at exactly the sustainable rate | ticket |

Both windows in each pair must be true. That is what makes the alert fire fast during an
outage and stay quiet during a brief blip.

## Why recording rules come first

The burn-rate expressions are unreadable and expensive inline:

```promql
# slow, duplicated in every alert, and easy to get subtly wrong
sum(rate(http_requests_total{job="shop-api",code=~"5.."}[5m]))
  / sum(rate(http_requests_total{job="shop-api"}[5m]))
```

`observability.yaml` defines `shop:request_error_ratio:rate5m` (and the 1h/6h/3d
variants) once, then the alerts are two comparators. Prometheus evaluates the recording
rule on its own schedule, so a dashboard and an alert never disagree.

## What to scrape, and what not to

| Scrape | Why |
|---|---|
| the app's `/metrics` on a dedicated port | one port, one job; never the public HTTP port |
| `kube-state-metrics` | desired vs available replicas is the only honest "is it healthy" signal |
| `node-exporter` | the node the pod landed on, for saturation |
| **not** the Ingress controller per-app | it has its own metrics; per-app duplication multiplies cardinality |

Cardinality is the failure mode: a label with a user id or a full URL path turns 12
series into 200k, and Prometheus OOMs. Labels are for grouping, not identity — see
`devsecops/sast/`'s findings about the same trap in a different tool.

## The pieces here

| Object | What it does |
|---|---|
| `ServiceMonitor` | tells the Prometheus Operator to scrape `shop-api` on port `http`, path `/metrics`, every 30 s |
| `PrometheusRule` | recording rules for the error ratio + two burn-rate alerts with `runbook_url` annotations |

`ServiceMonitor` and `PrometheusRule` are CRDs from kube-prometheus-stack: validated
here for shape only. Without the operator they are inert objects that `kubectl apply`
happily accepts — a real trap, because "I applied the monitoring" then means nothing.

## Checklist

- [ ] every workload has a `ServiceMonitor` and the target is `up`
- [ ] an SLO exists with a number the business agreed to (99.5% ≠ 99.95% in cost)
- [ ] alerts are burn-rate based, with `runbook_url` on each
- [ ] `for:` is long enough to survive a scrape hiccup (2 min minimum)
- [ ] no alert on a raw CPU/memory percentage as a page
- [ ] dashboards are provisioned from git, not clicked together
