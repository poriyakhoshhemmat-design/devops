# 04 — Backup: Proxmox Backup Server, and why snapshots are not one

A backup has three jobs: be **restorable**, be **off the failing box**, and be
**verifiable without a human guessing**. PBS is the only part of the Proxmox
family built for that; `vzdump` to an NFS share is what most people run until the
first restore.

## The chain of protection

```
guest disk
   │  qm snapshot            (seconds, same storage, dies with the storage)
   ▼
storage snapshot ──► pvesr ZFS replication   (warm copy on another node, copies corruption)
   │
   ▼  vzdump (snapshot mode, QEMU dirty bitmap)
PBS datastore  ── chunked · deduped · encrypted · verified
   │
   ▼  sync job (bandwidth limited, scheduled)
PBS replica at the second site  ──► optional: tape / cold export
```

Each arrow adds a failure domain. A snapshot protects you from *you*; replication
protects you from *hardware*; PBS protects you from *the cluster*; the offsite
sync protects you from *the site*.

## How PBS is different from a file share

| Feature | What it means in practice |
|---|---|
| **Fixed-size chunking** | each archive is split into 4 MiB chunks, stored once by content hash |
| **Deduplication** | identical chunks across guests, disks and days are stored once — 20 Debian guests share one base install |
| **Dirty bitmap (QEMU)** | after the first backup, only changed blocks are read — a 200 GiB disk with 6% daily churn backs up ~12 GiB |
| **Client-side encryption** | AES-256-GCM with a key stored in the PBS master key (or an external KMS); the server cannot read contents |
| **Verification** | scheduled re-read of chunks with checksums, so silent corruption is detected before a restore |
| **Prune + GC** | retention decisions (prune) and actual space reclamation (GC) are separate, scheduled jobs |
| **Sync** | datastore-to-datastore replication between PBS instances, bandwidth-limited |
| **Namespaces** | per-tenant sub-datastores with independent ACLs — one PBS for many teams |

The practical consequence: PBS storage is **not** sized like a file share. It is
sized by *retained unique chunks*, which is far smaller than "guests × days".

## Backup modes (vzdump)

| Mode | Consistency | Downtime | Requires |
|---|---|---|---|
| `snapshot` (default) | crash-consistent unless the guest agent freezes the FS | none | snapshot-capable storage (ZFS, RBD, LVM-thin, qcow2) |
| `suspend` | frozen I/O — consistent | seconds of I/O pause | nothing special; safe for `dir` storages |
| `stop` | fully consistent | guest shutdown for the duration | nothing; use for a DB you cannot quiesce otherwise |

For databases, the honest hierarchy is: **`stop` > app-level dump > `suspend` >
`snapshot`**. If the RTO allows a 5-minute shutdown window monthly, take a stopped
backup monthly and snapshots in between.

QEMU guest agent (`agent: 1` + `qemu-guest-agent` installed) is what makes
`snapshot` mode consistent for filesystems: PVE asks the guest to freeze, takes
the snapshot, thaws.

## Retention math you should do before sizing

Example, deliberately conservative: 4 guests × 200 GiB = **800 GiB** of guest
data, 6% daily change, `keep-daily 7`, `keep-weekly 4`, `keep-monthly 6`
(17 restore points).

| Quantity | Value |
|---|---|
| daily change | 800 GiB × 6% = **48 GiB/day** |
| worst-case extra footprint | 17 × 48 GiB = **816 GiB** (no dedupe between points) |
| realistic footprint (dedupe between consecutive points) | ~**280 GiB** extra → ~1080 GiB total |

Size the datastore for the **worst case** and let GC give you the difference —
a full PBS datastore is an outage in your backups, not a warning.

Restore and verify times for the same 800 GiB:

| Operation | 1 GbE (85% eff.) | 10 GbE (85% eff.) |
|---|---|---|
| full restore | ~129 min | ~13 min |
| verify (200–400 MB/s disk) | 34–68 min | 34–68 min (disk bound) |

Those numbers are why a backup network on 1 GbE is a *policy decision*: it caps
your restore. Incremental backups are fine on 1 GbE; restores are not.

## Datastore and job configuration

```bash
# on the PBS host
proxmox-backup-manager datastore create pbs-store /mnt/datastore/pbs-store \
  --gc-schedule daily --verify-new true

# PVE side: storage + scheduled backup
pvesm add pbs pbs-colo --server pbs-colo.lab.internal --datastore pbs-store \
  --username backup@pbs --password "$(cat /root/.pbs-token)" --fingerprint "$FPR"
```

Job policy that matches the risk:

| Job | Schedule | Mode | Notes |
|---|---|---|---|
| nightly incremental, production | daily 01:00 | snapshot | all guests, `--mailnotification failure` |
| weekly full-consistent | Sunday 03:00 | stop, prod DB guests only | outside the change window |
| config backup (`/etc/pve`) | weekly | files mode | the cluster config is not in any guest backup |
| verify | Saturday 04:00 | — | `outdated-after 30`, `ignore-verified false` |
| GC | daily | — | after prune; watch "removed chunks" |
| sync colo → home | every 30 min | — | bandwidth-limited, `--remove-vanished false` |

Order matters: **prune → GC → verify**. GC without prune frees nothing; verify
after GC re-reads what actually survived.

## Encryption and key custody

```bash
proxmox-backup-manager key show --keyfile /etc/proxmox-backup/master-public.pem
```

- Encryption is per **key**, not per datastore: losing the key loses the backups.
  Store a copy offline (paper in a safe, or a hardware token) — separate from the
  PBS host.
- `--crypt-mode` options let you use an external KMS so the key never sits on the
  PBS disk; that is the only version that survives "attacker has root on PBS".
- Without encryption, a compromised PBS = readable copies of every guest disk.
  With encryption and the key only on PVE nodes, a stolen PBS is useless data.

## Restore paths (all four matter)

| Need | Command | Downtime |
|---|---|---|
| whole guest back on the same cluster | `qm restore pbs-colo:backup/vm/100/2026-11-30T01:00:00Z --storage local-zfs` | guest restart |
| single file from a guest disk | `proxmox-backup-client mount ... ` then `qm guest file` or mount the image ro | none |
| one disk of a multi-disk guest | `qm restore --unique 1 --storage X` then attach | none |
| restore to a scratch ID to inspect | `qm restore ... --unique 1` to VM 999 | none |
| point-in-time (yesterday 14:00) | choose that snapshot from the list | guest restart |

```bash
# what is actually in the datastore
proxmox-backup-client list --repository backup@pbs@pbs-colo.lab.internal:pbs-store
proxmox-backup-client snapshots vm/100
# file-level browse without restoring
proxmox-backup-client mount vm/100/2026-11-30T01:00:00Z.pxar /mnt/restore --repository ...
```

## Restore testing policy

A backup nobody restored is a hypothesis. Minimum viable policy:

| Frequency | Test | Pass criteria |
|---|---|---|
| weekly | PBS verify job on new backups | 100% verified, no chunks with errors |
| monthly | restore one guest to a scratch ID, boot, run its health check | guest boots, app answers, data at expected timestamp |
| quarterly | restore the *database* guest, start the DB, run `CHECK TABLE`/`pg_amcheck`, count rows | integrity clean, row counts within expected delta |
| quarterly | simulate a site loss: restore from the **offsite** PBS only | RTO measured and recorded |
| yearly | key-loss drill: can you decrypt with the offline key copy? | restore succeeds from a key that was never on PBS |

Record the results in `runbooks/pbs-restore.md` (a table, append-only). The number
you are looking for is the *measured* RTO, not the planned one.

## What not to back up

| Object | Why not | Instead |
|---|---|---|
| Ceph OSD data | it is replicated cluster data, not a filesystem | cluster config + guest backups |
| `/var/lib/vz` on a node disk | it is already on PBS | nothing |
| guest swap / ephemeral temp | waste | exclude via `--exclude-path` |
| snapshots | they are not restorable objects | take a backup, then snapshot |
| 20 identical templates as 20 guests | dedupe handles it, but confusion does not | keep templates in one place, linked clones |

## Failure modes worth recognising

| Symptom | Cause | Fix |
|---|---|---|
| backup job "skipped: no space left" | datastore full, GC not running | run GC, prune, extend; alert on datastore usage |
| incremental as slow as full | dirty bitmap lost (guest restarted, storage doesn't support it) | expected after a reboot; the next one is fast again |
| `verification failed: chunk ...` | bit rot or interrupted write | delete that snapshot, re-backup, investigate disk SMART |
| sync job keeps failing | bandwidth limit too high / link flapping | lower `--rate`, check the tunnel |
| restore is 10× slower than backup | restore is single-stream from HDD-backed PBS | restore to SSD, or accept and raise RTO |
| guest boots from restore but app fails | crash-consistent backup of a running DB | use `stop` mode or app dumps for that guest |
