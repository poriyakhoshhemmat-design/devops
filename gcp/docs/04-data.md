# 04 — data: Cloud SQL, Spanner, GCS retention, BigQuery cost

## Cloud SQL: HA is a zone pair, not a region

| Setting | What it does | What it does not |
|---|---|---|
| `availability_type = REGIONAL` | a standby in another zone, automatic failover (~60 s, longer for large instances) | survive a region loss |
| read replica (same region) | read scaling | failover |
| **cross-region replica** | survive a region loss, **manual** promotion | automatic failover |
| `point_in_time_recovery_enabled` | binary-log based PITR | replace a logical backup for major-version moves |
| `deletion_protection` | stops `destroy` and console delete | stop a `DROP DATABASE` |

The parameter that decides your RTO is `backup_start_time` + retention: Cloud SQL keeps
automated backups for `retained_backups` (1–365, default 7) and **binary logs for a separate,
shorter window** (`transaction_log_retention_days`, max 7). So "PITR to 30 days" is not a
setting — it is 30 days of backups plus 7 days of binary logs, which means the realistic PITR
window is **7 days** unless you export logs elsewhere.

That is the kind of limit that is only discovered during a recovery.

## Spanner or Cloud SQL

| | Cloud SQL (Postgres/MySQL) | Spanner |
|---|---|---|
| consistency | single-region strong; cross-region replica is async | **external consistency** globally, by default |
| failover | 60 s+, manual for cross-region | automatic, no data loss (regional config) |
| scaling writes | vertical (bigger instance) | horizontal (add nodes) |
| cost at small scale | ~€50/month | ~€600+/month minimum (regional, 1 node) |
| cost at large scale | vertical ceiling | linear, and cheaper per transaction past a point |
| migration | trivial (it is Postgres) | a rewrite: no sequences, no `SELECT *` ordering, no triggers |
| when | almost always, until you hit the ceiling | multi-region writes, or >10k writes/s |

The honest rule: **Spanner is a rewrite, not a migration.** Choosing it for a small service is
choosing a six-month project to avoid a problem you do not have.

## GCS: the four bucket settings that are one-way doors

| Setting | Reversible? | Why it matters |
|---|---|---|
| **retention policy / bucket lock** | policy can be raised, not lowered; **lock is permanent** | compliance WORM. `bucket lock` cannot be undone by anyone, including the org admin |
| **uniform bucket-level access** | disabled only after 90 days | per-object ACLs otherwise; enabling it breaks tools that use them |
| **public access prevention** | reversible, but the org policy makes it not | the enforcement is the org policy, not the bucket |
| **soft delete** | window 7–90 days, and it bills | deleted objects stay billable; a `gcloud storage rm -r` is not a cost saving for 90 days |

Lifecycle is where the money is:

```json
{
  "rule": [
    {"action": {"type": "SetStorageClass", "storageClass": "NEARLINE"},
     "condition": {"age": 30, "matchesPrefix": ["logs/"]}},
    {"action": {"type": "SetStorageClass", "storageClass": "COLDLINE"},
     "condition": {"age": 90, "matchesPrefix": ["logs/"]}},
    {"action": {"type": "Delete"},
     "condition": {"age": 365, "matchesPrefix": ["logs/"]}},
    {"action": {"type": "Delete"},
     "condition": {"isLive": false, "numNewerVersions": 3}}
  ]
}
```

Storage classes, and the retrieval trap:

| Class | Storage €/GB/mo | Retrieval | Min duration |
|---|---|---|---|
| Standard | ~0.020 | free | none |
| Nearline | ~0.010 | ~0.01/GB | 30 days |
| Coldline | ~0.004 | ~0.02/GB | 90 days |
| Archive | ~0.0012 | ~0.05/GB | 365 days |

**Minimum storage duration is billed even if you delete early.** A 1 TB Nearline bucket deleted
after a week costs the full month. Lifecycle policies that move data to Archive and then delete
it 30 days later pay for a year of Archive — a real and common mistake.

## BigQuery: the only service where a query can cost more than the cluster

| Model | Price | When |
|---|---|---|
| on-demand | ~€6/TB scanned (first 1 TB/month free) | exploratory, spiky |
| editions / slots | ~€0.04/slot-hour, committed | predictable, >~100 TB/month scanned |

Two habits that cut the bill by an order of magnitude:

1. **Partition + cluster every table.** A `WHERE day = ...` on a partitioned table scans one
   partition; on an unpartitioned table it scans everything.
2. **`SELECT *` is the cost.** BigQuery bills bytes *read from columns*; selecting two of forty
   columns on a wide table is ~20× cheaper.

```sql
-- before running an expensive query, ask what it will cost (free, metadata only)
SELECT sum(total_bytes_processed)/1e12 AS tb
FROM `region-eu`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
WHERE job_type = 'QUERY' AND creation_time > TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
ORDER BY tb DESC LIMIT 10;
```

The `maximum_bytes_billed` setting is the guard rail: a query that would exceed it fails
instead of running. Set it on the project, not per query — humans forget.

## The restore drill

Same rule as `aws/docs/04-data.md`, and it is worth repeating because it is the step that is
skipped:

```bash
# Cloud SQL: restore to a new instance from a backup, and check the data
gcloud sql backups list --instance=prod-db --limit=5
gcloud sql instances clone prod-db prod-db-restore-test \
  --point-in-time "$(date -u -d '2 hours ago' +%FT%TZ)"

# GCS: object versioning is not a backup if the bucket is deleted
gcloud storage ls --all-versions gs://acme-app-assets/ | head

# BigQuery: a table snapshot, then a restore
bq cp acme:shop.orders acme:shop.orders_2026_12_02
```

The question to answer with a stopwatch: **first successful application request after a
restore**. Everything else is infrastructure.
