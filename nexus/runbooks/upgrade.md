# Runbook — upgrade Nexus

**Scope:** moving to a new 3.x release. Nexus has no rolling upgrade: it is one
process, one database, one maintenance window.

## 0. Preconditions

```bash
# current state, recorded
curl -s -u admin:… "$NEXUS_URL/service/rest/v1/status/check" | python3 -m json.tool

# a backup that you have restored before (see runbooks/restore.md)
#   - DB export task output
#   - blob store archive taken with the service stopped
df -h /var/lib/nexus          # need room for the archive, or archive to another host
```

| Do not start if | Because |
|---|---|
| quorum/cleanup/compaction task is running | a half-applied migration plus a task is the worst case |
| CI is mid-release | a failed publish during the window is unprovable |
| you cannot restore | the backup is the rollback |

## 1. Read the notes for the exact pair

| Rule | Detail |
|---|---|
| 3.x → 3.y | usually in-place, but check the release notes for required intermediate versions |
| major version change | there is a documented upgrade path; do not skip steps |
| edition change (OSS ↔ Pro) | license is applied after the upgrade, not before |
| plugin/format changes | a format deprecation can leave repos unreadable |

## 2. Upgrade (single node)

```bash
sudo systemctl stop nexus
sudo cp -a /opt/nexus /opt/nexus-$(date +%F)      # keep the old install for rollback
# install the new version into /opt/nexus (same data dir, same user)
sudo systemctl start nexus

# watch the migration rather than assuming
journalctl -u nexus -f | grep -iE 'migrat|upgrade|ERROR' &
```

First start runs database migrations. On a large instance this takes minutes, not
seconds; the UI returning 503 during it is normal.

## 3. Verify before declaring success

```bash
curl -sf "$NEXUS_URL/service/rest/v1/status" >/dev/null && echo "api ok"
./scripts/nexus-audit.sh
curl -s -u admin:… "$NEXUS_URL/service/rest/v1/repositories" | python3 -c 'import sys,json;print(len(json.load(sys.stdin)),"repos")'
./scripts/nexus-verify-cache.sh --format npm --package lodash --version 4.17.21
# and one real build through the group URLs - the only test that matters
```

| Check | Pass criteria |
|---|---|
| repositories | same list as `config/repos.groovy` |
| hosted artifacts | a known release downloads, checksum matches |
| proxy cache | warm fetch under the threshold |
| tasks | all scheduled tasks present and `lastRunResult=OK` |
| anonymous | still disabled |
| admin UI | loads over TLS with the expected certificate |

## 4. Rollback

```bash
sudo systemctl stop nexus
sudo mv /opt/nexus /opt/nexus-failed-$(date +%F)
sudo mv /opt/nexus-$(date +%F) /opt/nexus
# if the new version migrated the DB, restore the DB export from step 0 first:
#   stop, unpack export into $NEXUS_DATA_DIR/db, start
sudo systemctl start nexus
```

Downgrades are not supported in general; the reliable rollback is "same version as
the backup, restored state". Plan the window long enough to do that, not just to
upgrade.

## 5. After the window

- Re-run `scripts/nexus-bootstrap.sh --apply` (idempotent) to confirm nothing new in
  the release requires a config change.
- Note the new version in `config/nexus.env.example`'s comment if the heap or flags
  changed.
- Update CI images that pin `mc`/`curl` only if the release changed API behaviour.
- Record: window length, migration time, anything the restore drill would have
  missed.
