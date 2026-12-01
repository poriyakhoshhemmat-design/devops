# Runbook — restore from Proxmox Backup Server

**Scope:** a guest (or a file inside it) must come back from PBS. Includes the
"the site is gone, use the offsite copy" path.

## 0. Decide what you are restoring

| Need | Path | Downtime |
|---|---|---|
| whole guest, same cluster | `qm restore` to the original VMID | guest restart |
| whole guest, keep the broken one | `qm restore --unique 1` → new VMID | none until you cut over |
| one file/directory | mount the archive read-only, copy out | none |
| one disk of several | `qm restore --unique 1`, then swap the disk | none |
| from the offsite PBS | swap the storage/remote in the command below | restore time |

## 1. Find the right snapshot

```bash
# which datastore/remote, and what is in it
proxmox-backup-client snapshots vm/100 --repository backup@pbs@pbs-colo.lab.internal:pbs-store
proxmox-backup-client list --repository backup@pbs@pbs-colo.lab.internal:pbs-store

# PVE's own view, including backups taken through the storage
pvesm list pbs-colo --vmid 100
```

Pick the timestamp deliberately. "Latest" is not always right: after a bad
migration or a deleted table, you want the last good point, and that is usually a
specific time you can name.

## 2. Restore to a scratch ID first

Always, unless the outage is live and you accept the risk:

```bash
qm restore pbs-colo:backup/vm/100/2026-11-30T01:00:00Z \
  --storage ceph-vm --unique 1 --name 100-restore-test
qm start 999            # (whatever --unique allocated)
```

Verify: guest boots, `df -h` sane, services start, data at the expected timestamp,
database passes `CHECK TABLE` / `pg_amcheck`. Only then overwrite production.

## 3. Restore in place

```bash
qm stop 100                                   # required: no writes during restore
qm restore pbs-colo:backup/vm/100/2026-11-30T01:00:00Z --storage ceph-vm
qm start 100
```

Notes that save time:

- `--storage` must be a storage that can hold `images`; restoring a 200 GiB guest
  onto a nearly-full pool fails halfway. Check `pvesm status` first.
- Restoring to a **different** storage than the original requires the disk size to
  fit; thin storages accept it, raw LVM does not.
- HA: a restored guest that was HA-managed keeps its `ha-manager` entry; verify
  `ha-manager status` after the restore so it does not start a second copy.

## 4. File-level restore (no guest restart)

```bash
mkdir -p /mnt/pbs-restore
proxmox-backup-client mount vm/100/2026-11-30T01:00:00Z.pxar /mnt/pbs-restore \
  --repository backup@pbs@pbs-colo.lab.internal:pbs-store
# then copy what you need
cp -a /mnt/pbs-restore/var/lib/postgresql/data/base/16384 /tmp/recovered
umount /mnt/pbs-restore
```

For a single file inside a *disk image*, attach the restored image read-only to a
scratch VM instead of guessing offsets.

## 5. Offsite path (site A is gone)

```bash
# on the surviving site's PVE, with the home PBS defined as a storage
pvesm add pbs pbs-home --server pbs-home.lab.internal --datastore pbs-store \
  --username backup@pbs --fingerprint <fingerprint>
qm restore pbs-home:backup/vm/100/2026-11-30T01:00:00Z --storage <local> --unique 1
```

Then answer three questions in the incident log:

1. How long did DNS/service cutover take?
2. What was the actual data loss (last good snapshot → incident)?
3. Did the offsite copy have everything the primary had (sync lag)?

## 6. After any restore

- Run the guest's own integrity checks before announcing recovery.
- Re-enable the backup job and **run it once immediately** — the restored guest is
  currently unprotected.
- If the restore came from an old snapshot, check whether the cause of the incident
  is still present (a deleted table needs the app fixed, not just the data).
- Append a row to the drill table below.

## Drill log (append-only)

| Date | Guest | Source | Reason | Duration | Data loss | Notes |
|---|---|---|---|---|---|---|
| | | | | | | |
