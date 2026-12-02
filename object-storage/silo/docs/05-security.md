# 05 — Security: keys, policies, immutability, and the ransomware case

An object store accumulates everything you would hate to lose *and* the credentials
that read it. This is the part of the design that survives an attacker rather than
a disk failure.

## The four credential layers

| Layer | Example | Lifetime | Where it lives |
|---|---|---|---|
| **root** | `MINIO_ROOT_USER` | forever (rotate manually) | offline password manager, never in an app config |
| **IAM user + policy** | `svc-pgbackrest` | long | one per application, created by `silo-bootstrap.sh` |
| **STS** | `AssumeRole` / OIDC exchange | minutes–hours | nothing stored; the app re-exchanges |
| **presigned URL** | signed GET/PUT | minutes | generated on demand, never logged |

Rules that matter:

- **No application uses root.** Root exists for break-glass and for the bootstrap
  script; if an app has it, one compromised container owns every bucket.
- **One IAM user per application, named after it.** `mc admin user list` should
  read like your service inventory, and revoking a service is removing its user.
- **STS wherever the client can refresh credentials** (k8s workloads, CI). A
  long-lived key in a container environment is a key in a crash dump.
- **Presigned URLs inherit the signer's rights.** Sign with a scoped user, never
  with root, and keep the expiry short (5–15 min).

## Least-privilege policies

The templates in `config/policies/` are the three shapes that cover most services:

| File | Grants | Used by |
|---|---|---|
| `app-readwrite.json` | list/get/put/delete on one bucket prefix | Loki, Velero, app buckets |
| `backup-writeonly.json` | put + list (no delete) on one prefix | pgBackRest, dump jobs — a compromised backup client cannot wipe history |
| `worm-archive.json` | put + get, delete explicitly denied, object-lock enforced | compliance archives |

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": ["s3:PutObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"],
      "Resource": ["arn:aws:s3:::pg-backups/*"]
    },
    {
      "Effect": "Allow",
      "Action": ["s3:ListBucket", "s3:GetBucketLocation"],
      "Resource": ["arn:aws:s3:::pg-backups"],
      "Condition": { "StringLike": { "s3:prefix": ["pgbackrest/*"] } }
    },
    {
      "Effect": "Deny",
      "Action": ["s3:DeleteObject", "s3:DeleteObjectVersion", "s3:PutBucketPolicy"],
      "Resource": ["arn:aws:s3:::pg-backups/*"]
    }
  ]
}
```

The explicit `Deny` is what makes "write-only backup account" true even if someone
later attaches a broader policy: in S3 semantics, an explicit deny wins.

## Transport and at-rest encryption

| Control | Setting |
|---|---|
| TLS 1.2+ on every listener | `silo-node.service` serves 9000 with certs; nginx requires TLS 1.3-capable ciphers and HSTS |
| no plaintext 9000 on the app VLAN | firewall: 9000 reachable only from the TLS terminator and cluster peers |
| SSE-KMS for regulated buckets | KES → Vault/HSM; the key never lives on the storage node |
| SSE-S3 acceptable for the rest | still protects decommissioned drives |
| TLS to the peer site | site replication over the WireGuard link, with a real certificate on both names |

The custody rule: **if the KMS is inside the silo, "encrypted" means "obfuscated".**
`../config/kes-config.yaml` points KES at an external provider for exactly this reason.

## Immutability: the only real defence against deletion

Versioning keeps overwrites; **object lock** makes versions undeletable for a
period. Neither is retroactive — lock must be enabled at bucket creation.

```bash
# WORM bucket for compliance/backups that must survive an attacker with admin keys
mc mb silo-a/archive-worm
mc version enable silo-a/archive-worm
mc retention set --default GOVERNANCE 90d silo-a/archive-worm
# COMPLIANCE mode cannot be shortened or bypassed, even by root - choose the period carefully
```

| Mode | Who can shorten/remove | Use for |
|---|---|---|
| `GOVERNANCE` | users with `s3:BypassGovernanceRetention` | normal ops, backup protection with an escape hatch |
| `COMPLIANCE` | **nobody** until expiry | regulatory retention, ransomware defence |

The ransomware chain this design gives you:

1. **Object lock (COMPLIANCE)** — the attacker cannot delete or overwrite history.
2. **Versioning** — even unlocked overwrites keep the previous bytes.
3. **Site replication** — the second site has a copy (which also replicates the
   attacker's deletions, hence point 1).
4. **A third, offline copy** — replication is not isolation; a stolen admin key on
   site A can reach site B through the same replication credentials if they are
   shared. Rotate separate credentials per direction and keep one cold export.

## Network posture

| Path | Allowed |
|---|---|
| application VLAN → `s3.lab.internal:443` | yes |
| application VLAN → node IPs directly | no (forces the TLS name and the health-checked path) |
| management VLAN → `:9001` console / `mc admin` | jump host only |
| internet → anything | **nothing**; public buckets are an explicit, reviewed exception |
| peer site → API over WireGuard | yes, replication user only |

```bash
# audit for accidental public access: this must print nothing
mc anonymous get-json silo-a
mc anonymous get-json silo-a/pg-backups
```

A "temporary" public bucket is how customer data ends up in a search engine. If a
bucket must be public, put it behind a CDN, name it `public-*`, and add its
creation to the change log.

## Audit trail

| Signal | Where |
|---|---|
| admin actions (`mc admin ...`, policy changes) | `journalctl -u silo`, audit webhook |
| object-level access | MinIO audit log → ship to Loki/Elastic (`audit_webhook` in the env) |
| failed auth | 403 rate on the metrics endpoint; alert on a spike |
| replication identity | `mc admin replicate info`: who is allowed to write cross-site |

Ship the audit stream off the silo. An attacker with root on a node can turn
logging off; the copy that matters is the one already in your log store.

## Hardening checklist

- [ ] root credentials rotated from defaults, stored offline, used only for bootstrap
- [ ] one IAM user per application, policy scoped to bucket + prefix, `Deny` on delete where applicable
- [ ] STS/OIDC for in-cluster workloads; no long-lived keys in manifests or images
- [ ] TLS on 9000 and 443; plaintext 9000 unreachable from app VLANs
- [ ] SSE-KMS (external KES) on regulated buckets; key custody documented separately
- [ ] versioning on **every** bucket; object lock on archives and backup buckets
- [ ] `mc anonymous get-json` empty for every bucket, checked monthly
- [ ] audit webhook shipped off-box; retention ≥ 90 days
- [ ] quotas per tenant bucket; ILM abort rule on all buckets with large uploads
- [ ] replication uses a dedicated user, not root, and its rights are read/write only on the intended buckets
- [ ] offboarding: `mc admin user remove` + `mc admin policy detach` + rotate any shared key
