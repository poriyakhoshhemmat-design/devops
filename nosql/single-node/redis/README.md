# redis — single node

**Image:** `redis:7.4-alpine`. **Port:** 6379, bound to loopback.

Redis is a data structure server, and the configuration is the product decision: the same
binary is a cache, a job queue, or a session store, and each one fails differently. This
stack is set up as a **cache**. The README says what to change for the other two, because
copying this file for a queue is how 40 000 jobs disappear on a restart.

## What the settings are actually for

| Setting | Value here | Change it when |
|---|---|---|
| `maxmemory` | 768mb (container limit 1g) | the dataset grows — but keep it ~75% of the limit |
| `maxmemory-policy` | `allkeys-lru` | **queue** → `noeviction`; **sessions** → `volatile-lru` |
| `appendonly` | `no` | queue or sessions → `yes`, and accept ~2× write cost |
| `save` | 900/1, 300/100, 60/10000 | a cache can even run with persistence off |
| `slowlog-log-slower-than` | 10 ms | lower it while investigating a latency complaint |

The three-way rule, in one line each:

- **cache** — evict anything, lose anything, restart is free.
- **queue** — never evict (`noeviction`), always persist (`appendonly yes`), and the producer
  must handle write errors, because that is what `noeviction` produces when full.
- **sessions** — persist, `volatile-lru` so only keys with a TTL are evicted, and treat a
  flush as a mass logout.

## The failure modes this configuration addresses

1. **The container dies instead of evicting.** `maxmemory` equal to the container limit
   means the kernel OOM-kills the process before Redis's own eviction triggers. The symptom
   is a restart loop with `exit code 137` and a cache that is always cold.
2. **`noeviction` on a cache.** Every write returns `OOM command not allowed when used memory
   > 'maxmemory'`, the application logs "redis unavailable", and the instance is healthy.
3. **A RDB save that silently fails.** `fork()` refused because of `overcommit_memory`, or
   the dump written to a full disk. The log line is easy to miss; the restore is the moment
   you notice.
4. **The port exposed.** Redis on `0.0.0.0:6379` without a password is a well-known
   ransomware target. The compose file binds to `127.0.0.1` and requires a password; both are
   deliberate and both should stay.
5. **`KEYS *` in a request path.** O(n), single-threaded, blocks every other client. The slow
   log catches it — which is why it is on.

## Verify

```bash
docker compose up -d
docker compose exec redis sh -c 'redis-cli --no-auth-warning -a "$REDIS_PASSWORD" info memory | grep -E "used_memory_human|maxmemory_human|maxmemory_policy"'
docker compose exec redis sh -c 'redis-cli --no-auth-warning -a "$REDIS_PASSWORD" config get maxmemory-policy'
# evictions should be > 0 on a cache under load, and 0 on a queue (0 there means no data loss)
docker compose exec redis sh -c 'redis-cli --no-auth-warning -a "$REDIS_PASSWORD" info stats | grep -E "evicted_keys|expired_keys"'
# the slow log, if a request feels slow
docker compose exec redis sh -c 'redis-cli --no-auth-warning -a "$REDIS_PASSWORD" slowlog get 5'
```

## Backup

`scripts/backup.sh` performs a `BGSAVE`, waits for `rdb_bgsave_in_progress` to clear, verifies
the file, and copies it out. For a cache this is optional; for a queue it is not a backup but
a *snapshot of a moving target* — the right answer for a queue is a durable store behind it
(Postgres, Kafka), not an RDB of the queue.

## Related

- [`../../../relational/single-node/mariadb`](../../../relational/single-node/mariadb) and
  [`../../../relational/single-node/postgresql`](../../../relational/single-node/postgresql) —
  when the data must survive without a source of truth behind it.
- [`cluster/redis`](../../cluster/redis) — the same product with Sentinel and failover, which
  is a different problem (availability) from this one (capacity and eviction).
- [`helm/charts/redis`](../../../helm/charts/redis) — the same decisions as Kubernetes values.
