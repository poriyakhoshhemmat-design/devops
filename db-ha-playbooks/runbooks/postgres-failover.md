# PostgreSQL failover

Two modes: **planned** (switchover, zero data loss, you choose the moment) and
**unplanned** (primary died, you reconstruct). Both end with the old primary
demoted to a replica — never restarted as a primary.

## Preconditions

| Check | Command | Pass |
|---|---|---|
| Replica streaming | `make pg-status` | `state=streaming` |
| Lag | same | below your RPO window (bytes) |
| Sync standby | `SELECT sync_state FROM pg_stat_replication;` | `sync` if `synchronous_commit=on` |
| App pointed at pooler | app config | `DATABASE_URL` uses PgBouncer, not a host IP |

With `synchronous_commit=on` and a sync standby, planned failover loses nothing.
Unplanned failover loses at most the transactions the standby never received —
bounded by the lag you measured before the incident.

## Planned switchover

```bash
# 1. stop writes at the application (drain, scale to 0, or set the pooler to pause)
# 2. confirm the replica is fully caught up
psql -h pg-primary -U postgres -c "SELECT client_addr, state, sync_state,
  pg_wal_lsn_diff(pg_current_wal_lsn(), replay_lsn) AS lag_bytes FROM pg_stat_replication;"
# -> lag_bytes must be 0

# 3. promote
docker exec pg-replica pg_ctl promote -D /var/lib/postgresql/data/pgdata
# or: SELECT pg_promote();

# 4. verify it accepts writes
psql -h pg-replica -U app -d appdb -c "CREATE TABLE IF NOT EXISTS _switchover(ok bool); INSERT INTO _switchover VALUES (true);"

# 5. repoint the app (pooler upstream / service record), restart writes

# 6. demote the old primary
docker stop pg-primary
pg_ctl -D /var/lib/postgresql/data/pgdata stop -m fast   # if running outside docker
# rewind instead of a full rebuild when timelines diverged:
pg_rewind --target-pgdata=/var/lib/postgresql/data/pgdata \
  --source-server="host=pg-replica user=postgres dbname=postgres" \
  --progress
touch /var/lib/postgresql/data/pgdata/standby.signal   # pg_rewind does this with -R
docker start pg-primary
make pg-status   # both streaming, old primary now state=streaming as a standby
```

## Unplanned failover

1. **Confirm the primary is actually gone**, not partitioned: from a second host,
   `pg_isready -h pg-primary`, `ping`, and check whether the container still runs.
   Two reachable primaries is how you get split-brain and a lost timeline.
2. Promote the most advanced standby (highest `replay_lsn`):
   `SELECT client_addr, replay_lsn FROM pg_stat_replication;` is gone with the
   primary, so ask the standbys: `SELECT pg_last_wal_replay_lsn();`.
3. `pg_ctl promote` on that standby, verify writes, repoint the app.
4. Rebuild the old primary from the new one — `pg_basebackup`, not a restart.

## What never to do

- **Never** `docker start` the old primary and let clients connect. It still has
  `standby.signal` removed and will accept writes on a diverged timeline.
- **Never** promote a lagged standby "because it is faster" — you are choosing
  data loss with no measurement.
- **Never** run `pg_rewind` while the target is still running; it needs a clean
  shutdown or the cluster is corrupt afterwards.

## After the incident

- Record: detection time, decision time, promotion time, total write downtime,
  measured data loss.
- Fix the cause: flapping network, disk, OOM, or an unnoticed `wal_keep_size` gap.
- Run `make pg-restore-drill APPLY=1` — failovers that were never drilled are
  theatre.
