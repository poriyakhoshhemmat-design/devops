# Runbook — restore Nexus from backup

**Scope:** the instance is lost or corrupted and must be rebuilt from the export +
blob store archive. The reference procedure is `docs/04-operations.md`; this is the
operational version, with the checks that decide whether the restore is real.

## 0. What the backup set must contain

| Component | Source | Check |
|---|---|---|
| database export | *Export databases for backup* task → `backups/*.zip` | file exists, size non-zero, dated |
| blob store | filesystem archive of `/var/lib/nexus/blobs` taken **with the service stopped** | `tar -tzf` lists `default/content/…` |
| configuration | this repo (`config/repos.groovy`, `nexus.env.example`, nginx) | `git log -1` |
| version | the exact Nexus build the backup came from | `nexus.version` from the backup's `etc/` |

Restoring DB + blobs into a different Nexus version is unsupported. Match the
version first; upgrade after, deliberately.

## 1. Build an empty copy

```bash
# fresh VM, same Nexus version, empty data dir
sudo install -d -o nexus -g nexus /var/lib/nexus
sudo systemctl stop nexus
```

## 2. Put the state back

```bash
# blobs: must land exactly where they were (NEXUS_DATA_DIR/blobs)
sudo tar xzf nexus-blobs-YYYY-MM-DD.tgz -C /
# database: unpack the export so the DB files land in $NEXUS_DATA_DIR/db
sudo unzip -o nexus-export-YYYY-MM-DD.zip -d /var/lib/nexus/db
sudo chown -R nexus:nexus /var/lib/nexus
sudo systemctl start nexus
```

If the vendor's restore instructions for your version use a UI *Restore* action
instead of file placement, follow those — the invariant is the same: DB and blobs
from the same backup set, into an instance of the same version, with the service
stopped while you copy.

## 3. Prove it (in this order, stop at the first failure)

```bash
# 1. API up
curl -sf "$NEXUS_URL/service/rest/v1/status" >/dev/null && echo "api ok"

# 2. the expected repositories exist
curl -s -u admin:… "$NEXUS_URL/service/rest/v1/repositories" \
  | python3 -c 'import sys,json; print(sorted(r["name"] for r in json.load(sys.stdin)))'

# 3. a hosted artifact downloads and its checksum matches the source
curl -s -o /tmp/artifact.jar \
  "$NEXUS_URL/repository/maven-releases/com/acme/payments/1.4.2/payments-1.4.2.jar"
sha256sum /tmp/artifact.jar

# 4. a proxy artifact still serves from cache (no internet involved)
./scripts/nexus-verify-cache.sh --format npm --package lodash --version 4.17.21

# 5. a real build resolves through the restored instance
#    (one job, one lockfile - not the whole pipeline)
```

| Failure at step | Likely cause |
|---|---|
| 1 | version mismatch, DB locked by a stale process, or heap too small |
| 2 | DB restored but blobs missing → repo list comes from the DB, so a mismatch means partial restore |
| 3 | blob store path differs from the original (`NEXUS_DATA_DIR` moved) |
| 4 | proxy caches are gone (expected if you only restored hosted) — re-warm them |
| 5 | credentials/roles restored but tokens were issued after the backup |

## 4. After a successful restore

- Re-run `scripts/nexus-bootstrap.sh --apply` — it is idempotent and re-creates
  anything the backup predates (roles, newer repos).
- Re-check the task schedule: restored instances sometimes come back with tasks
  disabled or duplicated.
- Confirm published artifacts after the backup date are known. If CI released
  versions in between, those artifacts only exist in the image registry / git tags;
  re-publish deliberately rather than pretending the restore is complete.

## 5. Drill log (append-only)

| Date | Backup age | Version | Restore time | Verified by | Notes |
|---|---|---|---|---|---|
| | | | | | |

An untested restore of a repository manager is a hypothesis with a zip file
attached. Quarterly, into a scratch VM, with the clock running.
