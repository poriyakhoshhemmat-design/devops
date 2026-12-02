# object-storage — buckets, not files on a VM

Unstructured data (backups, images, build artefacts, log archives, database dumps) does
not belong on a filesystem you grow forever. Object storage gives you the three
properties that matter: **an API instead of a mount**, **redundancy below the
application**, and **a lifecycle that deletes without a cron job**.

```
object-storage/
└── silo/          S3-compatible, two sites, erasure sets, site replication  ← implemented
```

The directory is a section, not a single product: each subdirectory is one object-storage
implementation with its own README, config, scripts and runbooks. Today there is one.

## What is here

| Directory | Implementation | Why it exists in this repo |
|---|---|---|
| [`silo/`](silo) | S3-compatible, erasure-coded, two sites with replication | the self-hosted answer: object storage you run, on hardware you own, with a documented disaster story |

## What you might add next, and how to choose

| Option | Model | Choose it when | Trade-off |
|---|---|---|---|
| **silo** (here) | erasure sets + site replication | you own the hardware and want one namespace across two sites | you operate it: drives, heal, upgrades |
| **MinIO** | erasure sets, S3 API, active-active (AIStor for the commercial bits) | you want a familiar, widely documented drop-in with a big ecosystem | licence/feature split between community and commercial |
| **Ceph RGW** | object gateway on top of a Ceph cluster | you already run Ceph for block/file | RGW on top of Ceph means Ceph on-call too |
| **Garage / SeaweedFS** | lightweight, geo-distributed | small clusters, edge sites, "S3-ish is enough" | partial S3 API; check the endpoints you actually use |
| **Cloud S3 / GCS / Azure Blob** | managed | the data is already there, or compliance requires it | egress cost is the budget line nobody plans |

Selection criteria, in the order that actually decides it:

| Criterion | Why it dominates |
|---|---|
| **S3 API coverage** | if your clients use multipart upload, versioning, object lock, or presigned URLs, a partial implementation is a migration, not a swap |
| **Durability model** | erasure coding vs 3x replication is a 2–3x disk cost difference at the same durability |
| **Multi-site** | replication is either a feature you configure or a project you build |
| **Encryption / KMS** | server-side encryption with your own keys (SSE-KMS) is a compliance gate, not a nice-to-have |
| **Object lock / WORM** | ransomware protection and legal retention need immutable objects, not "a bucket policy we hope holds" |
| **Ops burden per TB** | the cheapest stack is the one you can still operate at 03:00 |

## Shared conventions (apply to every implementation in this section)

| Rule | Why |
|---|---|
| one bucket per application, one credential per bucket | a shared key means every leak is a full-tenant leak |
| no public buckets, ever | a public bucket is a data breach with a URL; the demo bucket is explicit and separate |
| lifecycle rules from day one | a bucket with no expiry is a disk that fills; ILM is configuration, not cleanup |
| versioning on for backup buckets, off for cache | versions multiply cost; caches do not need them |
| object lock on the archive bucket | immutability is the only defence that survives a compromised credential |
| names: `<team>-<purpose>-<env>` | `payments-backups-prod` reads better at 03:00 than `bucket1` |
| presigned URLs, not proxy downloads | the storage serves the bytes; your app should not be a file server |
| test a restore, not just an upload | the only proof an object store works is data coming back out |

## Where the rest of the repo depends on this

| Consumer | What it stores | Bucket |
|---|---|---|
| `databases/` | Postgres pgBackRest repo2, logical dumps | `pg-backups`, `db-dumps` |
| `nexus/` | cold blob store for big proxies | `nexus-cold` |
| `observability/elk-stack/` | snapshot repository (production, instead of a local path) | `es-snapshots` |
| `proxmox/` | PBS off-site copy | `pbs-archive` |

Those cross-references are documentation-level: nothing here is a hard dependency of
another stack's validation, which is why every section still validates without an object
store running.

## Adding another implementation

A new subdirectory is a mini-repo, and the bar is the same as `silo/`:

```
object-storage/<name>/
├── README.md      what it is, when to use it, verification status (what was actually run)
├── config/        real config files, not excerpts
├── scripts/       shellcheck-clean, dry-run by default where they mutate anything
└── runbooks/      the failures that take a cluster down: drive loss, quorum, restore
```

Then add a row to the table above and a `validate-<name>` target to the root `Makefile`.
The README's verification table must state honestly which parts were executed — a stack
that has never been started is labelled as such, not illustrated with invented output.

## Verification status

| Check | Status |
|---|---|
| `silo/` scripts: `shellcheck` + `bash -n` | passing |
| `silo/` bucket policies, ILM rules, KES config: JSON/YAML parse | passing |
| `silo-bootstrap.sh --dry-run` | passing (prints the exact calls it would make) |
| A running silo cluster | **not executed** — no object-storage node exists in the authoring environment; the README says so instead of showing a fabricated `mc admin info` |
