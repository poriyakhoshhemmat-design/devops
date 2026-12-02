# kube-prometheus-stack

**Chart:** `prometheus-community/kube-prometheus-stack` 66.2.1. **Why:** it installs the
operator, Prometheus, Alertmanager, Grafana, node-exporter, kube-state-metrics and the
default rule set in one release — the whole metrics plane, with the CRDs that every other
chart's ServiceMonitor depends on.

## The two settings that decide whether monitoring works

```yaml
serviceMonitorSelectorNilUsesHelmValues: false
podMonitorSelectorNilUsesHelmValues: false
```

With the defaults (`true`), Prometheus only picks up ServiceMonitors carrying
`release: <this release name>`. Every chart installed by a different release gets
ignored — no error, just an empty target list and `up == 0` nowhere to be seen. This is
the single most common "I installed the exporter and nothing appeared" cause, and it is
why the values files in this directory all set that label on their monitors.

## Other non-defaults worth knowing

| Value | Why |
|---|---|
| `retention: 15d` + `retentionSize: 40GB` | time OR size, whichever hits first — the size cap is what stops a cardinality explosion becoming a full disk |
| `storageSpec` PVC | without it the TSDB lives in an emptyDir and every reschedule is data loss |
| `externalLabels.cluster` | a second cluster writing into the same long-term store would otherwise silently overwrite these series |
| `alertmanager.replicas: 3` | AM gossips silences and notification state; 1 replica means a restart re-pages everything |
| `grafana.persistence: false` + dashboard sidecar | dashboards must come from git; a UI-saved dashboard is config that exists in one cluster only |
| `grafana.admin.existingSecret` | a literal password in values is a password in git |

## Sizing, honestly

| Ingestion | Requests | Notes |
|---|---|---|
| ≤ 50 hosts, ~200k active series | 500m / 2Gi | what these values assume |
| 50–200 hosts | 1 CPU / 4Gi + `retentionSize` | watch `prometheus_tsdb_head_series` |
| more | shard Prometheus + Thanos | one Prometheus cannot be made big enough by adding RAM |

## Upgrade notes

- The chart bundles CRDs (Prometheus, ServiceMonitor, PrometheusRule). CRDs are **not**
  upgraded by `helm upgrade` on 3.x by default — apply the CRD bundle first when the
  chart's CRD version changes, or the operator rejects objects it cannot parse.
- Rule changes redeploy Alertmanager config only. Prometheus rule files reload
  automatically (the operator writes them and Prometheus reloads), so "the alert did not
  fire" after a rule change is usually a selector, not a restart.

## Verify

```bash
kubectl -n monitoring get pods                 # operator, prometheus-0, 3 alertmanagers, grafana
kubectl -n monitoring port-forward svc/...-prometheus 9090 &
# the target list is the ground truth, not the Grafana datasource banner
curl -s localhost:9090/api/v1/targets | jq '.data.activeTargets | length'
curl -s localhost:9090/api/v1/rules   | jq '[.data.groups[].rules[] | select(.health!="ok")]'
```
