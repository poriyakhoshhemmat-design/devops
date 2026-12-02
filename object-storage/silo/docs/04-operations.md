# 04 — Operations: lifecycle, healing, upgrades, monitoring

The silo is quiet when it works. This is what you run so it stays that way, and
what you look at when it does not.

## Lifecycle (ILM): expiry, transition, abort

| Rule type | Example | Effect |
|---|---|---|
| expiry | `logs/` after 90 days | deletes objects (and non-current versions if configured) |
| transition | `archive/` → remote tier after 30 days | object moves to cheaper storage; reads become tiered |
| abort incomplete multipart | after 7 days | reclaims space from abandoned uploads — **always configure this** |
| noncurrent version expiry | 30 days | caps version growth on overwrite-heavy buckets |

```bash
mc ilm rule add silo-a/logs --expire-days 90
mc ilm rule add silo-a/archive --transition-days 30 --transition-tier COLD
mc ilm rule add silo-a/uploads --expire-all-object-versions --expire-delete-marker
mc ilm rule ls silo-a/logs
mc ilm export silo-a/logs > config/policies/ilm-logs.json   # keep it in git
```

Rules that prevent the two usual ILM incidents:

- **Expiry is not archival.** If compliance needs the object for 7 years, lock it
  (object lock) — expiry will happily delete it.
- **Without an abort rule**, an interrupted 200 GB upload keeps its parts forever
  and nobody notices until a capacity alert.
- **Versioning plus overwrite-heavy workloads** needs a noncurrent-version expiry,
  or the bucket grows without bound while "the current object" stays the same size.

## Quotas

```bash
mc quota set silo-a/pg-backups --size 40TiB
mc quota set silo-a/team-a --size 5TiB --requests 0   # size only
mc quota info silo-a/pg-backups
```

A quota is the difference between "one team filled the silo" and "an incident". Set
one per tenant bucket, at ~80% of what that tenant should use, and alert on
`mc quota info` usage crossing 75%.

## Healing and drive replacement

```bash
mc admin heal silo-a --dry-run          # what would be rebuilt
mc admin heal silo-a -r                 # recursive, continuous
mc admin heal silo-a --max-io 100       # throttle so clients keep their throughput
mc admin info silo-a                    # drive states: ok / offline / healing
```

| Situation | Expected | Procedure |
|---|---|---|
| one drive offline | no client impact, heal starts | `../runbooks/drive-failure.md` |
| node offline | writes continue (6/8 per set) | bring the node back; heal runs on return |
| two nodes offline | affected sets read-only | bring one back **first**, then the other; do not restart others |
| drive replaced with a blank disk | heal rebuilds from parity | format the new drive, mount it, `mc admin heal` picks it up |

Heal is I/O heavy and competes with clients: throttle it during business hours and
let it run at night. A heal that is "stuck at 99%" is usually waiting for the last
shard on a slow drive — check `mc admin info` per drive before assuming a bug.

## Upgrades

MinIO is a single binary; the rolling procedure is per node, and all nodes must
stay within a compatible release family.

```bash
# 1. snapshot the config that is not in the data path
sudo tar czf /root/silo-config-$(date +%F).tgz /etc/silo /etc/systemd/system/silo.service

# 2. one node at a time: stop, replace binary, start, verify before the next
sudo systemctl stop silo
sudo install -m 755 minio /usr/local/bin/minio
sudo systemctl start silo
mc admin info silo-a          # node returns, heal state sane
mc ready silo-a
```

| Rule | Why |
|---|---|
| never upgrade two nodes at once | with 4 nodes and 8-drive sets, two nodes down is the write-quorum edge |
| upgrade the second site after the first is verified | if a release regresses, you still have a working replica |
| keep the previous binary | rollback is "put the old binary back on the node" |
| read the release notes for replication changes | site replication is version-sensitive; a mismatched pair stops replicating |

## Monitoring: the six signals that matter

| Signal | Source | Alert |
|---|---|---|
| capacity per site | `mc admin info` → used % | > 75% warn, > 85% page |
| offline drives | `mc admin info`, `/minio/v2/metrics/cluster` | any drive offline > 10 min |
| heal progress stuck | `mc admin heal` status, metrics | heal pending growing for 1 h |
| replication pending size | `mc admin replicate status` | > 0 for 15 min, or growing |
| 5xx rate | metrics `s3_requests_errors_total` | any sustained 5xx |
| API latency p99 | metrics `s3_ttfb_seconds` | regression vs baseline |

Prometheus endpoint: `https://s3.lab.internal/minio/v2/metrics/cluster` with a
bearer token (`mc admin prometheus generate silo-a`). The
`observability/prometheus-stack/` in this monorepo already has a Prometheus and Alertmanager;
add the scrape and two rules (capacity, replication lag) rather than a new stack.

`../scripts/silo-audit.sh` prints all six in one read-only report, and exits non-zero
if any of them is outside its threshold — usable from cron or a blackbox probe.

## Configuration backup (the part that is not in the objects)

| Item | Where | Backup |
|---|---|---|
| env file (drives, root creds) | `/etc/silo/silo.env`, mode 600 | into the secrets store, not git |
| IAM users/policies | inside the cluster | `mc admin cluster iam export silo-a > iam.json` (encrypted at rest) |
| bucket metadata (versioning, lock, ILM, quota) | inside the cluster | `mc ilm export`, `mc quota info`, `mc version info` per bucket, committed to `config/` |
| TLS certs | `/etc/silo/certs` | ACME re-issues; keep the account key |
| KES config | `/etc/kes/kes-config.yaml` | yes — without it, SSE-KMS data is unreadable |

Drill: restore IAM into a scratch silo (`mc admin cluster iam import`) and prove a
service account still works. An IAM export that has never been imported is a
guess.

## DR drills worth running quarterly

| Drill | Do | Pass criteria |
|---|---|---|
| drive loss | pull one drive (or `systemctl stop` one node) | clients see no errors; heal completes; capacity normal |
| site outage | block the tunnel + stop site B | site A keeps serving; no client-visible 5xx |
| failover | point `s3.lab.internal` at site B | apps work with existing credentials; measured RPO recorded |
| resync | after the drill, `mc admin replicate resync start` | status returns to `Completed`, pending size 0 |
| ransomware | upload a test bucket, delete it with versions | object lock prevents it; restore path from versioning works |

Record each drill's duration in `../runbooks/site-loss.md` (append-only table). The
number you quote in an incident should come from a drill, not from hope.

## Housekeeping

| Task | Command | Frequency |
|---|---|---|
| list abandoned multipart uploads | `mc admin trace` / ILM abort rule | weekly (or never, with the rule) |
| audit public buckets | `mc anonymous get-json silo-a` → should be empty | monthly |
| review IAM | `mc admin user list`, `mc admin policy list` | quarterly |
| rotate application keys | issue new key, deploy, revoke old | on schedule / offboarding |
| verify replication | `scripts/silo-verify-replication.sh --samples 100` | monthly |
| capacity forecast | `mc admin info` trend | monthly |
