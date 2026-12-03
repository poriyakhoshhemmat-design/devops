# 04 — data: Multi-AZ vs Aurora, PITR, and the backup that was never restored

## RDS Multi-AZ is not a read replica

| | Multi-AZ (instance) | Multi-AZ (cluster, 2023+) | Read replica |
|---|---|---|---|
| failover | 60–120 s, DNS flips | ~35 s, two readable standbys | manual promote |
| reads from standby | no | yes (cluster) | yes |
| cost | 2× instance | 2–3× instance | +1 instance |
| when | default choice | needs faster failover or readable standby | read scaling, cross-region |

The failover number matters operationally: 60–120 s of write failures means the application
needs retry logic, or a proxy (RDS Proxy) in front. "Multi-AZ so we're HA" without retries is
a design that fails over into an outage.

**Aurora** is a different engine underneath: storage replicated 6-way across 3 AZs, failover
~30 s, replicas share the same storage (so no replica lag from redo apply, only from the
reader's own queue). It costs more per hour and less per I/O; at steady high write load it is
usually cheaper, at idle it usually is not.

## Backups: three separate things people conflate

| Mechanism | Covers | Restores to | Gotcha |
|---|---|---|---|
| automated backups (PITR) | the instance, continuously | any second within the retention window (1–35 days) | deleted with the instance unless `deletion_protection` / final snapshot |
| manual snapshot | a point in time | a new instance | lives in the region it was taken; must be **copied** to DR |
| logical dump (`pg_dump`) | selected schemas | anywhere, any version | slow, and the only option across major versions |

The parameter that quietly decides your RTO is **`backup_retention_period`**. A default of 0
means PITR is off entirely; 7 days means "the bad deploy was 9 days ago" is unrecoverable.
Production: **≥ 14, ideally 35**. It is not free (backup storage beyond the DB size is
billed), and it is the cheapest insurance in the account.

### Cross-region, which is a second decision

```hcl
resource "aws_db_instance" "primary" {
  backup_retention_period = 14
  copy_tags_to_snapshot   = true     # without this the DR snapshot has no tags, and no cost attribution
  # ...
}

# Automated backups do NOT replicate. A copy is a scheduled job you must own:
resource "aws_db_instance_automated_backups_replication" "dr" {
  provider               = aws.dr
  source_db_instance_arn = aws_db_instance.primary.arn
  retention_period       = 14
}
```

And the KMS key must exist in the DR region — a snapshot encrypted with a regional key cannot
be restored elsewhere. That is why `terraform/environments/prod` replicates the key
explicitly.

## S3: four settings that are one-way doors

| Setting | Why it is a door |
|---|---|
| **Object Lock** | enabled only at bucket creation. Compliance mode cannot be undone by anyone, including root, until retention expires. That is exactly right for audit logs and catastrophic for a bucket you misjudged |
| **Block Public Access** | four separate flags; `block_public_acls` alone still allows a bucket policy that grants public read |
| **Requester Pays** | fine for a data-sharing bucket, surprising when it is your own CI |
| **Bucket name** | globally unique forever; a deleted bucket name can be re-registered by anyone (the classic supply-chain attack on a hard-coded bucket name) |

Lifecycle is the cost lever:

```json
{"Rules": [
  {"ID": "abort-incomplete", "Status": "Enabled",
   "Filter": {"Prefix": ""},
   "AbortIncompleteMultipartUpload": {"DaysAfterInitiation": 7}},
  {"ID": "to-ia-then-glacier", "Status": "Enabled",
   "Filter": {"Prefix": "logs/"},
   "Transitions": [{"Days": 30, "StorageClass": "STANDARD_IA"},
                   {"Days": 90, "StorageClass": "GLACIER_IR"}],
   "Expiration": {"Days": 365},
   "NoncurrentVersionExpiration": {"NoncurrentDays": 30}}
]}
```

The first rule matters more than it looks: **incomplete multipart uploads are billed as
storage** and are invisible in the console's size column. A broken CI uploader can accumulate
terabytes.

## DynamoDB

- **On-demand** for spiky or unknown traffic; **provisioned + auto scaling** once the pattern
  is known — on-demand is ~6× the per-request price at steady load.
- **PITR on** (35 days). It is not a backup you can export, so combine it with a monthly
  export to S3.
- **A single hot partition throttles the table** regardless of total capacity. `ConsumedWrite
  Capacity` by partition key is the metric; a monotonically increasing key (timestamp, auto
  id as the *leading* key) is the cause.

## The only test that counts

```bash
# 1. restore into a throwaway instance, from the automated backup window
aws rds restore-db-instance-to-point-in-time \
  --source-db-instance-identifier prod-db \
  --target-db-instance-identifier dr-test-$(date +%Y%m%d) \
  --restore-time "$(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)" \
  --db-instance-class db.t3.medium --no-publicly-accessible

# 2. wait, then prove the data is the data
psql -h <new-endpoint> -c "select count(*), max(created_at) from orders;"

# 3. time it. That number is the RTO. The number in the design document is a hope.
# 4. destroy it, and fix whatever was missing from the runbook.
```

Quarterly, written down, with the elapsed time. A backup that has never been restored is a
hypothesis about RTO, and the quarterly drill is the only thing that turns it into a number.
