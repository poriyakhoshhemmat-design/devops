# 00 — Concepts: what object storage is, and what S3 refuses to be

Object storage is not a filesystem with a different API. It is a flat key-value
store for immutable blobs, and almost every operational surprise comes from
expecting filesystem behaviour.

## The three storage shapes

| | Block (RBD, LV, EBS) | File (NFS, SMB) | Object (S3) |
|---|---|---|---|
| Unit | fixed-size block | file/directory | object in a bucket |
| Access | a device, one writer | many readers, shared locks | HTTP API, unlimited readers |
| Rename | cheap (metadata) | cheap (metadata) | **copy + delete** |
| Partial write | yes | yes | **no** — replace the whole object |
| Metadata | none (it is raw) | inode/xattrs | key + system/user metadata (≤ 2 KB typical) |
| Scale | capacity-bound per volume | namespace-bound | effectively unbounded |
| Protocol | kernel block layer | POSIX | S3/HTTP |
| Use for | databases, VM disks | shared config, legacy apps | backups, media, logs, artifacts, k8s RWX |

## Vocabulary that maps to S3

| Term | Meaning | Gotcha |
|---|---|---|
| bucket | namespace for objects | globally unique per silo; name is part of the URL |
| object key | full path-like string (`a/b/c.txt`) | **not** a directory: `a/` is a prefix, not an inode |
| prefix / delimiter | listing aids | `LIST` is O(n) in the prefix; millions of keys make it slow |
| multipart upload | chunked PUT of a large object | parts ≥ 5 MiB; abandoned uploads leak space until aborted |
| versioning | keeps every overwrite/delete | **required for replication**; doubles metadata work, not data, until objects diverge |
| delete marker | the "deleted" placeholder under versioning | `DELETE` on a versioned bucket does not remove bytes |
| object lock / WORM | immutability with a retention date | must be enabled at bucket creation; cannot be undone |
| presigned URL | time-limited, signed GET/PUT | the credential in the URL is the *signer's* rights — scope the signer |
| lifecycle (ILM) | expiry/transition/abort rules | expiry deletes; it is not archival for compliance unless versions are locked |
| bucket policy | JSON resource policy | evaluated against the *bucket*, not global |
| STS | temporary credentials | short-lived, scoped by policy; the only correct way for apps in-cluster |

## The consistency model, precisely

S3 promises **read-after-write** for a new object and **eventual** consistency for
listings across a distributed store. In practice:

- `PUT` then `GET` on the same key: consistent (MinIO reads from the quorum that
  acked the write).
- `LIST` right after a `PUT`: may briefly miss the newest key on a large,
  multi-node deployment.
- Two clients writing the same key: last writer wins; with versioning, both
  versions exist and you can see which is which.
- Cross-site: **always asynchronous** (see `03-replication.md`). Reading an object
  from site B milliseconds after writing it to site A can legitimately miss.

Applications that cannot tolerate those three bullets should not use S3 for that
data path.

## Erasure coding vs replication (the capacity decision)

| Scheme | Overhead | Tolerates | Rebuild cost | When |
|---|---|---|---|---|
| 3× replication | 3.0× | 2 failures | copies a whole replica | small hot datasets, latency-critical |
| 2× replication | 2.0× | 1 failure | copies a replica | rarely worth it |
| erasure EC:4+4 | 2.0× | 3–4 drives per set | reads the surviving shards and recomputes | object storage, the default here |
| erasure EC:6+2 | 1.33× | 1–2 drives per set | more CPU per heal | capacity-heavy, low change rate |

Erasure coding costs CPU on read reconstruction and on heal, and buys capacity
efficiency that replication cannot. For a backup/archive silo, 4+4 is the honest
default: it survives a whole node and rebuilds from 5 of 8 shards.

## What S3 cannot do (and the workaround)

| You want | S3 reality | Instead |
|---|---|---|
| rename a 100 GB object | copy + delete (full data movement) | design keys so you never rename; or use versioning |
| append to a log file | objects are immutable | write numbered segments (`logs/2026/12/01/seg-0001`) and let lifecycle expire them |
| update a byte range | not possible | multipart upload replacing the object, or a database |
| POSIX locks / mmap | not possible | NFS, or a database |
| transactional multi-object write | not atomic | write a manifest object last, or use a database for state |
| fast listing of millions of keys | O(prefix) | partition prefixes by date/tenant, use inventory reports |
| per-object filesystem permissions | bucket policies + IAM only | object ACLs exist but are a footgun; avoid |
| cheap random small writes (1 kB) | every write is a full request + metadata | batch into larger objects, or use a database |

## Where object storage fits this platform

| Workload | Fit | Why |
|---|---|---|
| PostgreSQL/MariaDB backups (pgBackRest repo2, dumps) | excellent | append-only, rare reads, cheap capacity |
| Loki/Mimir/Thanos blocks | excellent | block-oriented, immutable |
| Velero / k8s PVC snapshots | excellent | designed for S3 |
| Container registry (Harbor backend) | good | content-addressed blobs |
| Static assets / media | good | CDN-friendly, presigned URLs |
| **Live database data files** | **never** | needs random writes and POSIX semantics |
| **VM disk images** | **no** | use Ceph RBD |
| Application state needing transactions | no | use a database |

## The decision this section makes

- **One silo per site**, each able to serve reads and writes alone.
- **Erasure coded**, so a node loss costs capacity headroom, not data.
- **Site-replicated** for a warm second copy (asynchronous, lag-monitored), and
  **versioning + object lock** for the delete/ransomware case, because
  replication faithfully replicates deletions too.
- **TLS everywhere, per-application keys, STS where possible**, and no bucket
  public by accident.
