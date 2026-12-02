# redis

**Chart:** `bitnami/redis` 20.6.1 — replication with sentinel, persistence, metrics.

## Decide what it is before you size it

| Role | Config that matters | Wrong choice looks like |
|---|---|---|
| **cache** | `maxmemory-policy allkeys-lru`, `appendonly no`, `maxmemory` set | no `maxmemory` → the pod is OOM-killed by the kernel instead of evicting |
| **queue** (BullMQ, Sidekiq, Celery) | `appendonly yes`, `noeviction`, persistence | an eviction silently drops jobs; a restart loses the queue |
| **session store** | persistence on, `maxmemory` with `volatile-lru` | sessions vanish on failover |

This file is configured as a **cache**. If the same cluster stores jobs, split it: one
Redis for cache (evictions fine) and one for queues (no evictions) is cheaper than an
incident where a cache flush deletes work.

## Non-defaults

| Value | Why |
|---|---|
| `sentinel.enabled: true` | automatic promotion; without it a primary loss means editing the app's env var |
| `replica.replicaCount: 2` | one replica cannot be promoted while also serving reads during a restart |
| `existingSecret` | a password literal in values is a password in git |
| `master.preStop` shutdown | a `SIGKILL` loses up to the last RDB snapshot |
| `maxmemory 1500mb` + pod limit 2Gi | headroom for fragmentation and replication buffers; Redis uses slightly more than `maxmemory` |

## Operational facts

1. **Replication is asynchronous.** A failover can lose the last few writes. If that is
   unacceptable, the answer is not Redis - it is a database.
2. **`KEYS *` is an outage.** It is O(n) and blocks the single thread. Use `SCAN`.
3. **One thread.** Redis does not scale with cores; it scales with shards (Redis Cluster).
   A pod with 8 CPUs and one Redis process is 7 idle cores.
4. **Persistence is not backup.** An RDB on the pod's PVC dies with the node. Back it up
   (velero or an RDB copy to object storage) if the data matters.

## Verify

```bash
kubectl -n redis get pods                     # master-0, replica-0/1, sentinel-0..2
kubectl -n redis exec redis-master-0 -- redis-cli -a "$REDIS_PASSWORD" info replication
kubectl -n redis exec redis-sentinel-0 -- redis-cli -p 26379 sentinel get-master-addr-by-name mymaster
kubectl -n redis exec redis-master-0 -- redis-cli -a "$REDIS_PASSWORD" config get maxmemory-policy
# and the metric that predicts the next incident:
#   redis_memory_used_bytes / redis_memory_max_bytes > 0.9  -> evictions or OOM
```
