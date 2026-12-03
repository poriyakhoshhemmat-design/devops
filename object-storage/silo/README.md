# silo — S3-compatible object storage, two sites, one namespace

The object storage tier for this platform: buckets that survive a node loss, a
read path that does not touch the hypervisors, and a second site that holds a
replicated, independently readable copy.

One implementation inside the [`object-storage/`](../) section — read
[`../README.md`](../README.md) for the comparison with the other options (MinIO
standalone, Ceph RGW, Garage, cloud S3) and the conventions every implementation
here follows.

**Engine assumption, stated up front:** the implementation here is **MinIO**
(AGPL community build) driven through the standard S3 API plus `mc admin`. That
choice is not arbitrary — "site replication" is a MinIO feature name, and the
admin surface used below is `mc`. The *concepts* (erasure sets, site replication,
ILM, bucket policies, KMS) map onto Ceph RGW, SeaweedFS or an appliance, so if you
run a different engine, swap the commands and keep the topology and the rules.

```
        site A: colocation                              site B: home / second DC
   ┌──────────────────────────────────┐          ┌──────────────────────────────┐
   │  silo-a                          │          │  silo-b                      │
   │  4 nodes × 4 drives = 16 drives   │  async   │  4 nodes × 4 drives          │
   │  erasure sets of 8, EC:4+4        │◀────────▶│  same layout, same buckets   │
   │  16 TB drives → 256 TB raw        │  site    │  (or a vetted subset)        │
   │              → 128 TB usable      │  replic. │                              │
   └───────────────┬──────────────────┘          └───────────────┬──────────────┘
                   │ 10.40.60.0/24  (storage VLAN, MTU 9000)      │ 10.50.60.0/24
                   │ nginx/micro LB on 443, TLS 1.3               │
        apps: PBS-adjacent archives, pgBackRest repo2, Loki/Mimir,
              Velero, k8s CSI (read-write-many), static assets
```

## Why object storage, and why a separate silo

| Requirement | Object storage (S3) | Block (RBD) | File (NFS) |
|---|---|---|---|
| Backups, archives, logs | yes, cheap and scalable | wasteful | works, one writer's semantics |
| Read-write-many across nodes | yes (S3 API + CSI) | yes, but a filesystem on top | yes, with locking pain |
| Lifecycle/expiry/WORM | native (ILM, object lock) | no | no |
| Random small writes | **no** — objects are immutable | yes | yes |
| POSIX (locks, rename, mmap) | **no** | via filesystem | yes |
| Capacity growth | add drives/nodes per set | add OSDs | extend array |

The silo is deliberately *outside* the PVE cluster: a backup target that shares
power, network and credentials with the thing it protects is not a backup, and an
object store that competes with Ceph for the same drives competes with guest I/O.

## What is inside

| Document | Scope |
|---|---|
| [`docs/00-concepts.md`](docs/00-concepts.md) | object vs block vs file, S3 semantics (keys, multipart, versioning, presigned URLs, object lock), consistency, erasure coding vs replication, and the ten things S3 cannot do |
| [`docs/01-architecture.md`](docs/01-architecture.md) | MinIO internals: server pools, erasure sets, quorum maths, healing, bitrot, IAM (built-in/OIDC/LDAP), KMS/SSE, bucket policies, STS |
| [`docs/02-site-topology.md`](docs/02-site-topology.md) | the local silo: 4 nodes × 4 drives, EC layout, capacity in GiB, network/VLAN/MTU, TLS termination, DNS, drive sizing, failure behaviour |
| [`docs/03-replication.md`](docs/03-replication.md) | site replication (active-active, IAM+bucket policy replication) vs per-bucket replication (one-way, prefix filters, multi-target), RPO/lag, conflict handling, promotion and re-sync |
| [`docs/04-operations.md`](docs/04-operations.md) | ILM tiering, quotas, healing and drive replacement, upgrades, metrics/alerts, config backup, DR drills |
| [`docs/05-security.md`](docs/05-security.md) | TLS, KMS/SSE modes, per-application keys and STS, bucket policy least privilege, public buckets, audit, ransomware posture |
| [`docs/06-applications.md`](docs/06-applications.md) | how the rest of this monorepo uses it: pgBackRest repo2-s3, Loki/Mimir, Velero, k8s CSI, PBS export, static assets |
| [`runbooks/`](runbooks) | drive failure, site loss, ransomware/accidental delete, upgrade |
| `config/` | systemd unit, env file, TLS LB, bucket policies, ILM rules, KMS config |
| `scripts/` | `silo-bootstrap.sh` (buckets/policies/ILM, dry-run by default), `silo-audit.sh` (read-only health + replication lag), `silo-verify-replication.sh` (checksum comparison between sites) |

## Capacity arithmetic (before you buy anything)

16 drives × 16 TB = **256 TB raw**, in two erasure sets of 8:

| Erasure code | Usable | Tolerates per set | Note |
|---|---|---|---|
| EC:4+4 | **128 TB** (50%) | 3 drives lost for writes, 4 for reads | the default here: survive a whole node |
| EC:6+2 | 192 TB (75%) | 1 drive for writes, 2 for reads | more capacity, much less margin |
| EC:8+4 (12-drive sets) | 171 TB (67%) | — | needs 12-drive sets, i.e. a different node count |

Losing one node (4 drives, 2 per set) leaves 6/8 drives per set and writes
continue. Losing **two** nodes breaks the write quorum: the silo goes read-only
until a node returns or healing completes. Plan 80% as the target fill level, so
~102 TB of objects on 128 TB usable.

## Two rules that keep this simple

1. **Replication is asynchronous.** RPO = replication lag, not zero. If an
   application cannot lose 15 minutes of objects, it needs its own synchronous
   mechanism (and object storage is then the wrong store).
2. **One silo per site, one namespace per purpose.** `silo-a` and `silo-b` are
   peers in a *site replication* group, not a stretched cluster: each site answers
   reads locally, and each survives alone.

## Quick start

```bash
# config: one env file per node, keys never in git
sudo install -m 600 config/silo.env.example /etc/silo/silo.env   # edit drives + credentials
sudo install -m 644 config/silo-node.service /etc/systemd/system/silo.service
sudo systemctl daemon-reload && sudo systemctl enable --now silo

# buckets, users, policies, ILM, replication (idempotent, dry-run first)
./scripts/silo-bootstrap.sh --dry-run
./scripts/silo-bootstrap.sh

# prove it
./scripts/silo-audit.sh
./scripts/silo-verify-replication.sh --samples 50
```

## What has not been run here

The scripts are `shellcheck`-clean, `bash -n`-clean, and `silo-bootstrap.sh`
prints every action in `--dry-run` without credentials. Nothing here was run
against a live MinIO cluster in the environment it was written in: the audit and
verification scripts are what compare a real deployment to this design, and the
runbooks mark the destructive step in each procedure.
