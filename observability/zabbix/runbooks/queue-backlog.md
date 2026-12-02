# Runbook: queue backlog / server overload

**Symptom.** Graphs lag behind real time by minutes to hours, the "Zabbix server"
dashboard shows a rising queue, the UI is slow, and eventually triggers fire on
**stale** data (a host that recovered still shows as down).

The queue is *values waiting to be written to the database*. It is a DB problem
99% of the time, and a poller problem the other 1%.

```
agents ──▶ pollers/trappers ──▶ [history cache] ──▶ DB syncers ──▶ PostgreSQL
                                     ▲ queue grows here
```

## §1 Confirm, with numbers

```bash
./scripts/audit.sh --db
# queue, value cache %, housekeeper busy — the three internal items
docker compose logs --tail=200 server | grep -iE 'slow|queue|housekeeper|cannot'
```

| Signal | Meaning |
|---|---|
| `zabbix[queue]` > 100 and rising | values are not reaching the DB |
| `zabbix[wcache,values,all]` at 100% of cache | value cache too small for the trigger count |
| `housekeeper busy` > 50% | housekeeping is competing with writes — the DB is already behind |
| `Disk is full` in the log | the actual cause, disguised as everything else |

## §2 Order of interventions (cheapest and safest first)

### a) Check disk first — always

```bash
docker compose exec db df -h /var/lib/postgresql/data
```

A full volume produces every symptom above and no useful error. If it is above 90%,
delete history instead of growing the disk:

```sql
-- oldest data first; this is what housekeeping would do, but you can do it now
DELETE FROM history_uint WHERE clock < extract(epoch FROM now()) - 90*86400;
-- repeat for history, history_str, history_log, history_text; then:
VACUUM ANALYZE history_uint;
```

Run it in batches (`LIMIT` with a loop) if the table is huge — one 50 GB DELETE takes
the table lock for minutes and makes the queue worse.

### b) Low-hanging collection cost

| Change | Effect |
|---|---|
| item interval 30 s → 60 s on busy templates | halves the write rate |
| delete "nice to have" items (per-interface byte counters on access ports) | large, immediate |
| disable discovery rules that run hourly and find nothing | removes polling + DB writes |

These are configuration changes: make them in the template (and in git), not per host.

### c) Housekeeping tuning

```ini
HousekeepingFrequency=1        # hourly; do not set 0 (disables it)
MaxHousekeeperDelete=5000      # rows per table per run; raise for big backlogs
```

If housekeeping still cannot finish in an hour, the real problem is retention × item
count. See §4.

### d) Database

| Symptom | Fix |
|---|---|
| high `iowait`, queue grows during writes | move the DB to SSD; a spinning disk cannot keep up with ~500 NVPS |
| `max_connections` reached | reduce `StartDBSyncers`' pool pressure: check `pg_stat_activity` |
| autovacuum never finishes | the history tables need `autovacuum_vacuum_scale_factor = 0.01` |
| > 1000 NVPS sustained | **TimescaleDB** — compression + retention policies instead of DELETE loops |

TimescaleDB is the honest threshold: it converts "delete 90 days every hour" into
"drop a chunk", and compresses history 10–20x. Below ~1000 NVPS, Postgres with correct
retention is fine.

## §3 If the pollers are the problem

Signs: queue small, CPU pegged, but values still late; `StartPollers` saturated in the
process view.

| Cause | Fix |
|---|---|
| 20+ unreachable hosts | `UnreachablePeriod`/`UnreachableDelay` are what stop them eating every poller — verify they are set |
| SNMP `Timeout=4` on a WAN device | raise to 6–10 for those hosts only, or put a proxy at the site |
| one slow script item | move it to an external check with its own timeout |
| `StartPreprocessors` too low | every value passes through preprocessing; 8 is a floor |

## §4 The structural fix

Write the numbers down before choosing:

```
NVPS   = sum(items / interval)        # from Reports → System information
GB/day = NVPS * 86400 * ~80 bytes     # history + indexes, order of magnitude
```

Then decide:

| NVPS | Decision |
|---|---|
| < 500 | one Postgres, 90 d history, 365 d trends, SSD |
| 500–1000 | same, plus per-template interval review and `autovacuum` tuning |
| 1000–5000 | TimescaleDB, retention policy, separate DB host |
| > 5000 | TimescaleDB on dedicated hardware, or split by proxy per site so a site's backlog cannot starve the rest |

## §5 After the incident

1. **Enable the self-monitoring template** if it was not linked (`Template App Zabbix Server`)
   — the queue item is the only early warning you get.
2. Add an alert on `zabbix[queue] > 100 for 10m` into the same router as everything
   else (see `../docs/04-alerting-and-escalation.md`).
3. Record the NVPS and GB/day in the change that fixed it. The next capacity question
   starts from those two numbers, not from guesswork.
