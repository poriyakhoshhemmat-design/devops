# Runbook — site loss and failover

**Scope:** one silo site is gone (power, network, fire) or unreachable for long
enough that the replication queue is lost. The other site must carry the service,
and you must know your RPO before you promise anything.

## 0. What "site replication" does and does not give you

| Property | Reality |
|---|---|
| reads/writes at either site | yes, both sites are active |
| automatic failover | **no** — clients must be pointed at the surviving site |
| zero data loss | **no** — replication is asynchronous; RPO = pending queue at the moment of loss |
| identity continuity | yes, IAM is replicated, so existing keys still work at the other site |
| deletion protection | **no** — deletes replicate; that is what object lock is for |

## 1. Confirm the loss, not a local network problem

```bash
./scripts/silo-audit.sh --no-replication        # local site health
ping -c3 s3a.lab.internal
curl -sSf https://s3a.lab.internal:9000/minio/health/cluster -o /dev/null && echo up || echo down
mc admin info silo-a                            # from the surviving site, over the tunnel
```

If site A answers from site B, the failure is in a client's path (DNS, firewall,
route) — not a site loss. Check that first; it is the common case.

## 2. Measure the RPO before you fail over

```bash
# on the surviving site, before the lost site is unreachable for long:
mc admin replicate status silo-b
# "Pending Size" / "Pending Count" = objects written at A that B has not seen yet
```

| Situation | RPO |
|---|---|
| site died cleanly, queue drained | seconds–minutes |
| site died during a write burst | the pending size at that instant |
| queue was lost (site down for days) | everything written at A after the last replicated object |
| site burned | only what B has — and that is the honest answer |

Write the number down before you tell anyone "we're fine".

## 3. Fail over (client-side)

| Step | Action |
|---|---|
| 1 | confirm the surviving site is healthy: `mc ready silo-b`, `silo-audit.sh` |
| 2 | repoint DNS `s3.lab.internal` → site B VIP (or change app endpoints) |
| 3 | verify a known key reads: `mc cat silo-b/pg-backups/<known-object> \| head -c 100` |
| 4 | verify **write**: upload a test object, then `mc ls` it |
| 5 | check credential continuity: the app's key must still work (IAM replicated) |
| 6 | announce the RPO you measured in step 2, not "zero" |

| Do | Do not |
|---|---|
| fail over at the DNS/app layer | change `MINIO_SITE_NAME` or rebuild the peer relationship |
| keep using the same bucket names | create parallel buckets "for the outage" — they will still be there in a year |
| leave the lost site's replication out of the picture until it is back | point site A's DNS at site B's IPs (breaks certificate names and confuses replication bookkeeping) |

## 4. When the lost site comes back

```bash
# 1. it must NOT be treated as a source of truth anymore
mc admin info silo-a              # is it online, are its drives healthy?
mc admin replicate info silo-a    # is it still a member of the group?

# 2. resync: re-walks metadata on both sides and re-queues anything missing
mc admin replicate resync start silo-a silo-b
mc admin replicate resync status silo-a     # wait for Completed

# 3. only then consider failing back (a second DNS change)
```

| Case | Action |
|---|---|
| site down < replication queue retention, no resync needed | replication catches up on its own; watch pending drain |
| site down long, queue lost | resync (above), then verify with `silo-verify-replication.sh` |
| site rebuilt from scratch (new drives) | `mc admin replicate rm silo-a`, re-create buckets/versioning, `mc admin replicate add`, resync |
| site returned with **older** data and you already wrote at B | resync is mandatory: without it the older versions can win on timestamps |

## 5. Prove the mirror is real

```bash
./scripts/silo-verify-replication.sh --bucket pg-backups --samples 50
# expect: 50 identical, 0 missing, 0 mismatched
```

A resync that reports `Completed` while objects are missing usually means the
target rejected them (policy, retention, size). `mc replicate status silo-b`
lists failed objects with the reason.

## 6. Drill log (append-only — the numbers matter more than the plan)

| Date | Scenario | RPO measured | Failover time | Failback time | Notes |
|---|---|---|---|---|---|
| | | | | | |

## 7. After the incident

- Was the RPO acceptable to each consumer? `logs` losing 10 minutes is fine;
  `pg-backups` losing the last increment is not (that is why pgBackRest writes to
  both sites directly, not only via replication).
- Did any application hard-code a node IP? That is the fix list.
- Did DNS TTL make the failover slow? Lower it before the next attempt, not during.
- If the queue was lost: what is the alert that would have caught the growing
  `Pending Size` earlier?
