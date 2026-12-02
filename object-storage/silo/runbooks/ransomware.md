# Runbook — ransomware or accidental mass deletion

**Scope:** an object or an entire bucket was deleted, overwritten, or encrypted by
malware with valid credentials. Replication has probably already copied the damage
to the second site — that is expected, and it is why the answer is versioning,
object lock and an offline copy, in that order.

## 0. Stop the bleeding (order matters)

```bash
# 1. revoke the credential that is doing the damage - not the whole service
mc admin user disable silo-a <suspect-user>
# or, if it is a shared key, revoke it entirely:
mc admin user remove silo-a <suspect-user>

# 2. stop replication so the damage does not propagate further
mc replicate rm silo-a/<bucket> --all --force    # per-bucket rules
#    (site replication: do NOT remove the site; instead break the link, see below)

# 3. snapshot the evidence before cleanup
mc admin trace silo-a > /root/trace-$(date +%s).log 2>&1 &
#    and export the audit stream you shipped off-box (that copy is authoritative)
```

| Do | Why |
|---|---|
| disable the identity, not the cluster | you may need admin access to restore |
| stop replication early | every minute of replication copies more deletions to site B |
| keep the logs | the audit stream off-box is the only tamper-resistant evidence |
| do not delete "suspicious" objects | they may be the only remaining versions |

For **site replication**, breaking it is heavier: `mc admin replicate rm silo-a` on
the surviving site removes the peer relationship (IAM included). Confirm with a
second person before doing it — you will re-add and resync afterwards.

## 1. Assess what is actually gone

```bash
# which buckets, which prefixes, how many versions
mc ls --recursive --versions silo-a/<bucket> | tail -20
mc admin trace silo-a --verbose | grep -i delete   # live view of delete traffic

# object lock: are the versions protected?
mc retention info --recursive silo-a/archive-worm | head
```

| Situation | Recovery path |
|---|---|
| versioning **enabled**, objects deleted | restore previous versions (step 2) — nothing is lost |
| versioning enabled **and** object lock | deletions were refused; find what *was* changed instead |
| versioning suspended/never enabled | objects are gone at this site; go to site B (step 3) |
| both sites versioned, both deleted | the offline/cold copy is the only path (step 4) |

## 2. Restore from versions (the common case)

```bash
# list versions of one object (newest first)
mc ls --versions silo-a/pg-backups/pgbackrest/backup/db/2026-12-01/

# copy a specific version back over the current one
mc cp --version-id <VERSION_ID> \
      silo-a/pg-backups/pgbackrest/backup/db/2026-12-01/file \
      silo-a/pg-backups/pgbackrest/backup/db/2026-12-01/file

# a whole prefix: iterate versions and restore the newest non-deleted one
mc ls --recursive --versions silo-a/<bucket>/<prefix> \
  | awk '$NF ~ /^v/ {print}' | head    # inspect first, then script the restore
```

Restore into a **scratch bucket first** if more than a handful of objects:
`mc mirror --preserve silo-a/<bucket>/<prefix> silo-a/<bucket>-restore/<prefix>`.
Verify the data (row counts, checksums, a `pgbackrest check`) before you overwrite
production keys.

## 3. Site B is the second chance

Only if B has versions the attacker did not reach (B was unreachable, or
replication was stopped in step 0):

```bash
mc ls --versions silo-b/<bucket>/<prefix> | head
mc mirror --preserve silo-b/<bucket>/<prefix> silo-a/<bucket>/<prefix>
```

This is exactly why step 0 stops replication: otherwise B's copies of the deleted
versions arrive before you get there.

## 4. The offline copy (last resort)

| Copy | Restore mechanism |
|---|---|
| `pgBackRest` repo2 (silo) **and** repo1 (local) | restore from repo1 if the silo is compromised |
| cold/offline export of a bucket | re-upload with `mc mirror --preserve` |
| tape/media export | operator restore, verify, then re-upload |
| a third site | `mc mirror` back, then re-add replication |

If none of those exists for the affected data, the honest statement is that it is
gone. That is the finding the postmortem writes down, with the control that would
have prevented it.

## 5. Recover the service

```bash
# 1. re-enable the legitimate identities with NEW credentials
mc admin user add silo-a svc-app "<new secret>"
mc admin policy attach silo-a svc-app-policy --user svc-app

# 2. re-establish replication and resync (metadata comparison, then queue)
mc admin replicate add silo-a silo-b
mc admin replicate resync start silo-a silo-b

# 3. verify the mirror, and the restore path
./scripts/silo-audit.sh
./scripts/silo-verify-replication.sh --bucket <bucket> --samples 100
```

## 6. Why this cannot happen the same way again

| Control | Status in this design |
|---|---|
| versioning on all data buckets | `silo-bootstrap.sh` enables it; audit warns if not |
| object lock (GOVERNANCE/COMPLIANCE) on archives and backups | configured in bootstrap; cannot be undone after the fact |
| write-only credentials for backup clients | `backup-writeonly.json` denies delete explicitly |
| no root in applications | one IAM user per service |
| replication stoppable in one command | documented in step 0 |
| a copy that replication cannot reach | cold export / repo1 / third site — the only real answer |

## 7. Postmortem questions

1. Which credential was used, and how was it obtained? (audit log, off-box copy)
2. How long between the first deletion and the stop of replication? That is the
   exposure window.
3. Did the audit alert fire on the deletion rate? If there is no such alert yet,
   that is the first action item.
4. Which control would have made this a non-event: object lock, write-only keys, or
   a copy outside the replication topology?
