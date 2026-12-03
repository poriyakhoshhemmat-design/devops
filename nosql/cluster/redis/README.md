# redis — cluster (Sentinel)

Three data nodes, three sentinels, automatic failover. This is the **availability** problem,
not the single-node "cache or queue?" problem.

## Sentinel and Cluster are different products

| | **Sentinel** (this directory) | **Redis Cluster** |
|---|---|---|
| dataset | one, replicated to N nodes | sharded across masters, each with replicas |
| scaling | vertical (bigger node) | horizontal (more masters) |
| client | asks a sentinel for the master address | must support cluster redirection (`MOVED`) |
| multi-key ops | work | fail if the keys hash to different slots — `MGET`, transactions, Lua |
| failover | sentinel quorum promotes a replica | a replica of the shard is promoted |
| when | **almost always**, and always first | when the working set or write rate no longer fits one node |

Moving to Cluster later is not a configuration change: it is a key-layout decision (hash tags
to keep related keys in one slot) and an application change. Sentinel keeps every command and
every transaction working, which is why it is the default here.

## The numbers that decide behaviour

| Setting | Here | What it controls |
|---|---|---|
| `sentinel monitor … 2` (quorum) | 2 of 3 | how many sentinels must agree the master is down before failing over |
| `down-after-milliseconds` | 5000 | how unresponsive a master must be to count as down |
| `failover-timeout` | 180000 | retry window, and the minimum time before promoting the same master again |
| `parallel-syncs` | 1 | replicas reconfigured at once — 1 keeps reads served during the resync |
| `min-replicas-to-write` | 1, lag ≤ 10 s | the primary refuses writes when it is down to zero healthy replicas |

**Quorum must be odd and ≥ 3.** Two sentinels cannot form a quorum after one failure — which
is precisely when you need a failover. Five is the usual step up for a bigger estate.

## The failure modes this configuration is built around

1. **Sentinel co-located with the data node it watches.** One host failure takes a Redis node
   *and* the sentinel that could vote. With 3 of each on 3 hosts, you need the sentinels and
   the data nodes spread so that no single host loss can break quorum. Compose puts them
   together for a lab; production separates them.
2. **A read-only sentinel config file.** Sentinel rewrites its config with the current master
   and epoch. Mount it read-only and a restart reverts to the topology at build time — the
   classic "failover worked, then the cluster forgot it and tried to promote the old primary".
3. **`masterauth` missing on a replica.** The replica starts, `INFO` says `role:slave`, and the
   link never comes up. The log says `NOAUTH Authentication required` — and the dashboard shows
   a "replica" that is a cold empty copy.
4. **Promoting a badly lagged replica.** Sentinel picks the most up-to-date replica it can, but
   `min-replicas-to-write` is what stops the primary accepting writes while it is the only copy
   left. Without it, a partition silently produces divergence.
5. **Clients that cache the master address forever.** Sentinel's job is to tell clients the new
   address; a client that connected once and never re-resolved keeps writing to a node that is
   now a replica — those writes are rejected (good) or, if it was promoted away, silently lost.

## Verify and drill

```bash
docker compose up -d
./scripts/check-redis-ha.sh          # exactly one primary, replicas in sync, sentinels agree

# the drill that matters: kill the primary and watch the topology recover
docker compose stop redis-0
watch -n1 'docker compose exec -T sentinel-0 redis-cli -p 26379 sentinel get-master-addr-by-name mymaster'
#   → a replica address within ~10-20s (down-after 5s + election)
./scripts/check-redis-ha.sh          # now exactly one primary, and it is a different node
docker compose start redis-0         # it rejoins as a REPLICA, not as the old primary
```

That last line is the one people are surprised by: a node that comes back does not reclaim the
role. Redis asks Sentinel, and Sentinel says "you are a replica of X now".

## What is not here

- **Cluster (sharded) topology** — documented, not deployed. It changes the key model, so it is
  a decision to make deliberately (see the comparison table).
- **TLS** — Redis 6+ supports it; the compose here is plaintext inside a private network. If
  Redis crosses a trust boundary, `tls-port` + `tls-auth-clients yes` and a CA is the work.
- **Per-application ACL users** — noted in the config, not created, because the user list is
  application-specific. The default user with a password is the lab setting.

## Related

- [`../../single-node/redis`](../../single-node/redis) — the cache/queue/session decision, and
  the single-node baseline this topology replicates.
- [`../mongodb`](../mongodb) — the other replicated store here, where elections are consensus
  (Raft-like) rather than sentinel voting.
- [`../../../helm/charts/redis`](../../../helm/charts/redis) — the Kubernetes form: `architecture:
  replication` runs sentinel inside the StatefulSet.
