# 01 — Architecture: how the silo actually stores bytes

This is the layer that decides whether a drive failure is a page or an outage.
Read it once before sizing anything.

## Server pools and erasure sets

```
silo-a
├── pool-1 (added at install)
│   ├── erasure set 1  ← drives 1-8  (spread across nodes 1-4)
│   └── erasure set 2  ← drives 9-16 (spread across nodes 1-4)
└── pool-2 (added later, to grow capacity)
    ├── erasure set 3  ← drives 17-24
    └── erasure set 4  ← drives 25-32
```

| Concept | Meaning | Consequence |
|---|---|---|
| **pool** | a group of nodes added in one expansion step | objects are written to the pool that has space; you cannot shrink a pool |
| **erasure set** | the drives that hold one object's shards (8 here) | an object lives in exactly one set; failure tolerance is **per set**, not per cluster |
| **drive** | one filesystem on one disk | JBOD, one directory per drive, no RAID underneath |
| **shard** | data or parity fragment of an object | `EC:4` = 4 data + 4 parity shards of every part |

Two rules that follow:

1. **Never put a hardware RAID under MinIO.** Erasure coding already provides
   redundancy; RAID doubles the failure domain and hides individual drive health.
2. **Erasure-set size is chosen at install** (drives per set), and adding drives
   to a pool later does not change existing sets. If you need a different EC
   level, plan it before the first byte.

## Quorum: the number that matters at 3 a.m.

For a set of `D + P` drives:

| Operation | Requires | EC:4+4 (8 drives) | EC:6+2 (8 drives) |
|---|---|---|---|
| write | data shards + 1 online | 5 → tolerates 3 down | 7 → tolerates 1 down |
| read | data shards online | 4 → tolerates 4 down | 6 → tolerates 2 down |
| heal | data shards + spare capacity | rebuilds 4 lost shards | rebuilds 2 |

So with EC:4+4 and 4 nodes × 4 drives:

- lose **one node** (2 drives per set): 6/8 → writes continue;
- lose **two nodes** (4 drives in one set): 4/8 → **read-only** in that set until a
  node returns or healing catches up;
- lose a single drive: no visible impact, healing starts immediately.

The exact quorum is version-dependent; `mc admin info silo-a` prints the drive
count and state, and `mc admin heal --dry-run` tells you what a heal would do
before it does it.

## Bitrot and integrity

Every shard is checksummed (HighwayHash) at write time. On read, a shard whose
checksum does not match is treated as missing and reconstructed from parity; heal
then rewrites it. That is why:

- **`mc admin heal` output is the health signal**, not "the drive is mounted";
- a drive with silent corruption does not return bad data, it gets fixed or
  dropped from the set — as long as quorum allows reconstruction;
- backing up a silo with `rsync` is meaningless (you would copy shards, not
  objects). Use replication or the S3 API.

## Deployment shape

| Option | Use when | Notes |
|---|---|---|
| `minio` binary + systemd (this repo) | you own the OS, want the fewest moving parts | one unit per node, drives as `MINIO_VOLUMES` |
| container + hostPath drives | you standardise on containers | do not put drives on a container volume backed by an overlay fs |
| Kubernetes operator | you already run k8s | CSI/operator lifecycles add a layer; object storage usually does not belong in the cluster it serves |

Everything below assumes the systemd shape, because a silo whose storage depends
on the orchestrator it backs up is a circular dependency.

## Identity and access inside the silo

| Layer | What it is | Use here |
|---|---|---|
| root credentials | `MINIO_ROOT_USER`/`PASSWORD`, full admin | break-glass only; rotated, stored offline |
| IAM users | long-lived, with attached policies | one per application, scoped to its buckets |
| STS | temporary credentials via `AssumeRole`/OIDC | in-cluster apps that can refresh |
| bucket policy | JSON resource policy on the bucket | grants cross-account/service access, enforces TLS |
| object ACLs | per-object grants | **avoid**: the S3 ACL model is legacy and easy to leak |

The pattern for applications: a service account in the IdP → `mc admin sts` (or
OIDC exchange) → short-lived credentials scoped by a policy that names one bucket
and one prefix. Long-lived keys are the exception, for tools that cannot do STS
(pgBackRest, some CSI drivers).

## Encryption

| Mode | Key lives | Threat covered | Threat not covered |
|---|---|---|---|
| no TLS | — | nothing | everything (credentials and data in the clear) |
| TLS only | — | network eavesdropping | anyone with drive access |
| SSE-S3 | MinIO's own KMS/master key | drive theft, disk decommission | KMS compromise |
| SSE-KMS | external KMS (Vault, KES + HSM) | drive theft + key custody separation | misconfigured key policy |

`../config/kes-config.yaml` in this directory wires MinIO to KES so the data key never
sits on the storage nodes. That is the difference between "encrypted" and
"encrypted with a custody story".

## What lives outside the data path

| Component | Function | Failure impact |
|---|---|---|
| TLS terminator (nginx / L4 VIP) | one name, four backends | if it dies, clients lose the name — keep it redundant or use DNS round-robin |
| reverse-proxy health checks | removes a failed node from rotation | wrong health check (e.g. TCP-only) sends clients to a read-only node |
| Prometheus scrape | metrics on :9000/minio/v2/metrics/cluster | no alerting on quorum/heal/lag |
| KES | key management | writes fail if SSE-KMS is required and KES is gone — that is intentional |
| DNS | `s3.lab.internal` → VIP | clients hard-coding node IPs break on any change |

## Failure behaviour, in one table

| Failure | Data available | Writes | Recovery |
|---|---|---|---|
| 1 drive | yes | yes | automatic heal, minutes per GB |
| 1 node | yes | yes (6/8 per set) | node rejoins, then heal |
| 2 nodes | read-only in affected sets | **no** | bring a node back; do not "help" by restarting others |
| 1 pool's worth of nodes (multi-pool) | yes, other pools serve | yes for other pools | heal after return |
| whole site loses power | site B serves its replica | local site down | site B is read/write independently |
| KMS unavailable | yes (data stays decryptable by running processes) | no, for new SSE-KMS objects | restore KES before accepting writes |
| TLS terminator down | yes via node IPs | yes | restore the VIP; check why it was single |

## Capacity headroom

MinIO needs free space to heal into: a heal writes reconstructed shards, and a
pool at 100% cannot heal. Keep **80% of usable** as the ceiling, alert at 75%, and
remember that erasure coding capacity is per set — an unbalanced set (different
drive sizes) wastes the difference on every set.
