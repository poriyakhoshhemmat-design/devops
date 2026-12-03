# 06 — Applications: what actually uses the silo

A storage tier nobody writes to is a science project. This is the wiring for the
rest of this monorepo, with the caveats that make each one work in practice.

## Summary

| Consumer | Bucket | Pattern | Notes |
|---|---|---|---|
| PostgreSQL backups (`pgBackRest`, `relational/cluster/postgres`) | `pg-backups` | repo2 (S3) next to the local repo | write-only credentials |
| MariaDB logical dumps | `mariadb-dumps` | `mariadb-dump | gzip | mc pipe` | dated keys, ILM expiry |
| Loki / Mimir (`observability/prometheus-stack`) | `logs` | native S3 block storage | versioning off, ILM expiry on |
| Velero (`kubernetes`) | `velero` | native S3 backend | STS credentials in k8s |
| Container registry (Harbor) | `registry` | S3 backend for blobs | content-addressed, no deletes |
| Static assets / media | `assets-prod` | presigned URLs behind CDN | only public-by-design bucket |
| PBS exports (cold) | `pbs-exports` | client-side export, not a datastore | see the caveat below |

## pgBackRest: a second repository, off the cluster

`relational/cluster/postgres/pgbackrest.conf` already has a commented `repo2`. The
silo is what makes it real:

```ini
# repo2: object storage in the other site - survives losing the PVE cluster
repo2-type=s3
repo2-s3-bucket=pg-backups
repo2-s3-endpoint=s3.lab.internal
repo2-s3-region=us-east-1
repo2-s3-uri-style=path
repo2-s3-key=<access-key>
repo2-s3-key-secret=<secret>
repo2-retention-full=8
repo2-cipher-type=aes-256-cbc
repo2-cipher-pass=<from-secret-store>

# backups then go to both repositories
[global]
repo1-retention-full=4
repo1-retention-diff=14
```

| Detail | Why |
|---|---|
| `repo2-cipher-type` | client-side encryption: a compromised silo still cannot read the dumps |
| `uri-style=path` | MinIO is path-style; virtual-host style needs wildcard DNS |
| write-only credentials | pgBackRest never deletes; the policy enforces that |
| separate retention per repo | the offsite copy can keep more (8 vs 4 fulls) |

Verify with `pgbackrest --stanza=main info --repo2` after the first backup, and
once a quarter do a restore **from repo2 only** — that is the copy that survives
the cluster.

## Loki / Mimir: logs in object storage

```yaml
# observability/prometheus-stack/loki/loki-config.yml (excerpt)
common:
  storage:
    s3:
      endpoint: s3.lab.internal:9000
      bucketnames: logs
      access_key_id: ${LOKI_S3_ACCESS_KEY}
      secret_access_key: ${LOKI_S3_SECRET_KEY}
      s3forcepathstyle: true
      insecure: false
storage_config:
  tsdb_shipper:
    active_index_directory: /loki/tsdb-index
    cache_location: /loki/tsdb-cache
limits_config:
  retention_period: 336h
```

| Setting | Reason |
|---|---|
| versioning **off** for `logs` | logs are append-only; versioning multiplies cost for no benefit |
| ILM expiry = retention | Loki's own retention plus bucket lifecycle must agree, or space never comes back |
| separate bucket per environment | a dev log flood must not evict prod logs |
| STS where supported | else a dedicated key with `PutObject`/`GetObject`/`ListBucket` only |

## Velero: cluster backups off the PVE box

```bash
velero install \
  --provider aws \
  --plugins velero/velero-plugin-for-aws:v1.9.0 \
  --bucket velero \
  --backup-location-config region=us-east-1,s3ForcePathStyle=true,s3Url=https://s3.lab.internal:9000 \
  --snapshot-location-config region=us-east-1 \
  --secret-file ./credentials-velero        # access key + secret, not root
```

| Caveat | What to do |
|---|---|
| PV snapshots come from the CSI driver, not Velero | with Ceph RBD, snapshots are Ceph; Velero backs up manifests + restic/kopia data |
| kopia/restic repository is the real data path | it writes millions of small objects — perfect for the silo, bad for a NAS |
| schedule retention in Velero **and** ILM | two retentions that disagree means orphaned data |
| restore test | `velero restore create --from-backup <x> --namespace <ns>` into a scratch namespace quarterly |

## Container registry (Harbor)

```yaml
# harbor.yml
storage_service:
  s3:
    accesskey: <key>
    secretkey: <secret>
    regionendpoint: https://s3.lab.internal:9000
    bucket: registry
    region: us-east-1
    secure: true
    v4auth: true
    chunksize: 5242880
    rootdirectory: /
```

| Rule | Why |
|---|---|
| versioning off, ILM only for untagged manifests | blobs are content-addressed; versions duplicate nothing but metadata |
| dedicated key | registry writes are bursty and must not share a quota with backups |
| do not enable object lock here | Harbor garbage collection needs to delete |

## Static assets and presigned URLs

```python
# application side: hand out a time-limited URL instead of proxying bytes
url = s3.generate_presigned_url(
    "get_object",
    Params={"Bucket": "assets-prod", "Key": f"media/{asset_id}"},
    ExpiresIn=900,                      # 15 min
)
```

| Rule | Why |
|---|---|
| sign with a scoped user, never root | a leaked URL carries the signer's rights |
| short expiry | forwarded URLs outlive the page that needed them |
| CDN in front for public media | the silo is not a web server; caching belongs at the edge |
| `assets-prod` is the only public bucket | reviewed, named, and in the change log |

## MariaDB dumps: the one-liner that is actually safe

```bash
# write-through, no local disk copy, no partial objects on failure
set -o pipefail
mariadb-dump --single-transaction --quick appdb \
  | gzip -1 \
  | mc pipe silo-a/mariadb-dumps/appdb/$(date -u +%Y/%m/%d)/appdb.sql.gz

# prove it is readable (an unverified dump is a hypothesis)
mc cat silo-a/mariadb-dumps/appdb/$(date -u +%Y/%m/%d)/appdb.sql.gz \
  | gunzip | head -20
```

`mc pipe` fails the whole pipeline if the upload fails, so `pipefail` + a successful
`mc cat` afterwards is the minimum verification. Retain with ILM (`--expire-days
30`), not with a shell `find -delete`.

## PBS: the honest caveat

**Proxmox Backup Server does not support S3 as a datastore.** Its storage is a
local/chunked directory (or a tape/removable target), and `sync` requires another
PBS. So the silo is *not* a PBS backup target, and pretending otherwise with an
`s3fs` mount is a bad idea (latency, dedupe/GC behaviour, and a second failure
domain bolted onto the first).

What the silo is used for in that context:

| Need | Approach |
|---|---|
| cold export of a PBS datastore | `proxmox-backup-client` export → `mc pipe` into `pbs-exports` (breaks dedupe, so it is a last resort, not the retention plan) |
| guest file-level archives | `vzdump --mode files` → `tar` → silo |
| the real PBS copy | a second **PBS** at the other site with `sync` (see `proxmox/docs/04-backup.md`) |
| k8s/DB/registry/logs | the silo, as above — these are its actual jobs |

Stating that plainly is more useful than a topology diagram that hides it: PBS
protects the hypervisor platform, the silo protects application data, and each has
its own second-site mechanism.

## Wiring checklist for a new consumer

- [ ] a bucket named after the consumer, versioning decided (on for data, off for logs)
- [ ] an IAM user with the narrowest policy template from `config/policies/`
- [ ] credentials delivered via the secret store, never in git or an image
- [ ] ILM: expiry if append-only; abort-multipart always
- [ ] quota sized to the tenant, alerted at 75%
- [ ] replication proven with `mc ls --recursive` on both sites
- [ ] a restore/read test written down (not "it uploads fine")
