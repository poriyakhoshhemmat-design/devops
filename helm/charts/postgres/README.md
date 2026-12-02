# postgres — CloudNativePG

**Chart:** `cloudnative-pg/cloudnative-pg` (operator). **Database:** `cluster.yaml` in
this directory, applied after the operator.

## Why an operator and not a chart

| | StatefulSet chart | CloudNativePG |
|---|---|---|
| failover | you promote a replica by hand | automatic, with a coordinator election |
| backups | a CronJob you hope runs | `ScheduledBackup` CR + WAL archiving → PITR |
| scaling | edit a StatefulSet, pray | `instances: 5`, operator handles the rest |
| major upgrade | dump/restore by hand | `pg_upgrade` orchestrated by the operator |
| read replicas | service juggling | `Pooler` CR (PgBouncer) + read services |

## What `cluster.yaml` sets, and why

| Field | Value | Reason |
|---|---|---|
| `instances` | 3 | one primary + two replicas; a 2-instance cluster has no spare during failover |
| `storage.size` | 50Gi | a PVC cannot shrink; start larger than you think |
| `walStorage` | separate 10Gi | WAL on its own volume keeps data I/O predictable and backup streaming independent |
| `postgresql.parameters` | `shared_buffers`, `work_mem`, … | sized for the pod's **memory limit**, not the host's RAM |
| `bootstrap.initdb` | encoding UTF8, locale C | a locale change later means a dump/restore |
| `backup.barmanObjectStore` | Silo S3 | backups off the cluster; a backup on the same disk is not a backup |
| `monitoring.enablePodMonitor` | true | the operator's exporter sidecar, scraped by kube-prometheus-stack |

## The three things that catch people

1. **`shared_buffers` sized against the host.** The pod limit is 2Gi; a `shared_buffers=4GB`
   inherited from a VM template will OOM-kill the container on first load.
2. **Backups without a restore drill.** `ScheduledBackup` proves nothing. Restore into a
   scratch namespace quarterly (`kubectl cnpg backup` / a `Cluster` with
   `bootstrap.recovery`), and time it — that number is your RTO.
3. **Operator upgrade order.** CRDs first, then the chart. Reversing it leaves the
   operator unable to parse its own objects and it stops reconciling — silently, with the
   pods still running.

## Verify

```bash
kubectl -n shop get cluster pg-main            # INSTANCES 3/3, STATUS Cluster in healthy state
kubectl -n shop get pods -l cnpg.io/cluster=pg-main
kubectl -n shop exec pg-main-1 -- psql -U postgres -c 'select pg_is_in_recovery();'   # t on a replica
kubectl -n shop get backup,scheduledbackup     # a completed backup in the last 24h
# the only test that counts: a restore into a scratch namespace
```
