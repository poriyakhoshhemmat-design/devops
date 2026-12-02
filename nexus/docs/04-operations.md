# 04 — Operations: tasks, backups, monitoring, capacity

The repository is a cache with a database inside it. Cache can be rebuilt; the
database and hosted artifacts cannot, and everything below follows from that split.

## The task schedule (this is the maintenance)

| Task | Schedule | Why |
|---|---|---|
| Cleanup repositories (npm, pypi, maven, docker) | daily 02:00 | applies cleanup policies; marks assets for deletion |
| Compact blob store | weekly, 30 min after cleanup | **actually reclaims disk** |
| Export databases for backup | daily 02:30 | the only consistent DB backup |
| Repository health check (if available in your edition) | weekly | HEAD-samples proxy content, finds broken upstreams early |
| Rebuild metadata (per format) | on demand | after "the version exists but is not visible" |
| Invalidate cache (per repo) | on demand | after publishing a version upstream that you already 404'd |

```bash
# schedule from the API (idempotent: check first)
curl -s -u admin:… "$NEXUS_URL/service/rest/v1/tasks" | jq -r '.[] | "\(.name)\t\(.type)"'
```

Two failure modes worth calling out:

- **Cleanup without compaction** — the UI shows space "freed", `df` does not. This
  is the most common "Nexus is eating the disk" ticket.
- **Compaction during business hours** — it is I/O heavy and pauses uploads; schedule
  it with the cleanup, off-hours.

## Backup: DB + blob store, same version

| Component | How | Frequency |
|---|---|---|
| database | *Export databases for backup* task (writes a zip into `backups/`) | daily |
| blob store (`default`) | filesystem snapshot or `tar` while the service is stopped | daily |
| `config/repos.groovy`, `config/` | git (this repo) | on change |
| TLS certificates | ACME re-issues; keep the account key | — |

```bash
# consistent pair: stop, archive, start (a few seconds for a small instance)
sudo systemctl stop nexus
sudo tar czf /backup/nexus-$(date +%F).tgz \
     /var/lib/nexus/blobs /var/lib/nexus/db /var/lib/nexus/etc
sudo systemctl start nexus
```

| Rule | Reason |
|---|---|
| **stop the service** for a filesystem-level backup | copying an active blob store + DB gives a corrupt pair |
| export the DB with the task, then copy the .zip | the export is consistent by construction |
| keep the previous distribution alongside the backup | restoring DB+blobs into a *different version* is unsupported |
| restore drill quarterly, into a scratch instance | an unverified backup of a repository is a guess |

Restore drill (also in `runbooks/restore.md`):

1. fresh VM, **same Nexus version**, empty data dir
2. stop, unpack the archive so `db/`, `etc/`, `blobs/` land where they were
3. start, `curl -sf $NEXUS_URL/service/rest/v1/status`
4. `GET /service/rest/v1/repositories` → the same list as `config/repos.groovy`
5. download one hosted artifact and compare its SHA-256 with the source
6. run a build that resolves through the restored instance

## Monitoring: five signals, no more

| Signal | Source | Alert |
|---|---|---|
| instance up | `GET /service/rest/v1/status` | down > 2 min |
| disk free | filesystem check on the blob store path | < 15% free |
| blob store growth | API + `df` trend | +10% week over week with no new repos |
| failed tasks | `/service/rest/v1/tasks` (`lastRunResult != OK`) | any cleanup/compaction failure |
| 5xx / latency on the group URLs | nginx logs + `nexus-verify-cache.sh` timing | p99 > 2 s for a cache hit |

```bash
# Prometheus endpoint (token generated in the UI: Administration → System → Metrics)
curl -s -H "Authorization: Bearer $NEXUS_METRICS_TOKEN" \
     "$NEXUS_URL/service/metrics/prometheus" | head -20
```

Add the scrape to the `observability/prometheus-stack/` Prometheus in this monorepo and keep the
alerts small: a repository manager that pages for CPU is a repository manager nobody
trusts.

## Capacity and growth

| Lever | Effect |
|---|---|
| tighter cleanup policies | the only thing that makes a proxy stop growing |
| move `docker-*` blob store to S3 (`object-storage/silo/`) | cache capacity stops being a node problem |
| dedupe is not a feature to rely on | group repos point at proxies; they do not duplicate bytes |
| one blob store per format tier | lets you compact/replicate the docker store separately |
| 500 GiB plan with the `02` policies | roughly 2× the observed steady state; alert at 85% |

## Upstream outages: the playbook

| Upstream | What still works | What does not | Action |
|---|---|---|---|
| Maven Central down | all cached artifacts, all hosted | new coordinates | nothing for an hour; CI stays green |
| npmjs down | cached packages | new packages, `npm audit` | do not bypass the proxy — wait, or use the documented override |
| PyPI down | cached wheels | new packages | same |
| Docker Hub down | cached images | new base images | same; base images should be pinned and cached anyway |
| **Nexus down** | nothing | everything | `runbooks/upstream-outage.md`, or restore from backup |

The interesting failure is the last one: a proxy whose only copy of a dependency was
the cache is a single point of failure for builds. That is why hosted artifacts are
backed up and proxies are treated as disposable — the recovery is "restore, then
re-warm the cache from CI", not "repair the blob store".

## Housekeeping

| Task | Frequency |
|---|---|
| review task failures | weekly |
| `nexus-audit.sh` (health, anonymous access, task state) | weekly |
| prune `raw-uploads` | monthly |
| check that hosted repos still match what CI released (`GET /service/rest/v1/components`) | quarterly |
| rotate CI deploy tokens | quarterly / on offboarding |
| review anonymous access is still off | monthly |
| capacity forecast (trend, not absolute) | monthly |

## Log locations that matter in an incident

| What | Where |
|---|---|
| service log | `/var/lib/nexus/log/nexus.log`, `journalctl -u nexus` |
| request log (who asked for what) | `/var/lib/nexus/log/request.log` |
| task history | UI → System → Tasks, and `/service/rest/v1/tasks` |
| GC/compaction output | task log; it names the blob store and bytes freed |
| nginx access log | where the 502s and client errors show up first |
