# Runbook — ZFS pool degraded or faulted

**Scope:** `zpool status` shows `DEGRADED`, a disk is `FAULTED`, or checksum errors
appeared. Guests may still be running; the goal is to restore redundancy without
turning a degraded pool into a lost one.

## 1. Read the state, do not guess

```bash
zpool status -xv            # every pool, verbose, with errors
zpool status -g             # GUIDs, so a replaced disk is unambiguous
zpool iostat -v 2 5         # where the I/O is going, and per-vdev latency
dmesg | grep -i -E 'nvme|ata|error|reset'
smartctl -a /dev/nvme1n1 | head -30
```

| State | Meaning | Urgency |
|---|---|---|
| `DEGRADED` with a mirror member `FAULTED` | one copy lost, reads still fine | replace now; pool is vulnerable |
| `DEGRADED` raidz with one disk `FAULTED` | one parity disk lost | replace now, before a second |
| `FAULTED` pool / `UNAVAIL` | no redundancy left | data access may fail: read `pbs-restore.md` in parallel |
| checksum errors on one disk, `ONLINE` | disk/cable lying about writes | `zpool clear` after replacing the cable/disk; watch counters |

## 2. Replace the disk

```bash
# mirror member (fast: copies only the mirror's other half)
zpool offline tank /dev/nvme1n1          # keeps the pool serving reads
# physical swap, then:
zpool replace tank /dev/nvme1n1 /dev/nvme4n1
zpool status tank                         # "resilver in progress"

# raidz member (slow: reads the whole vdev)
zpool replace tank /dev/nvme1n1 /dev/nvme4n1
```

| Concern | Action |
|---|---|
| wrong new device name | `zpool labelclear /dev/nvme4n1` first, and confirm with `lsblk -o NAME,SERIAL,MODEL` |
| resilvering takes hours | expected on raidz; consider `zfs set resilver_defer` only if you know why |
| guest I/O degraded during resilver | raise `zfs_resilver_min_time_ms`, or accept; do not stop the resilver |

Do not `zpool destroy` and recreate "to make it clean". That is data loss with
extra steps.

## 3. If the pool is `FAULTED` (no redundancy)

1. Stop guests writing to it: `qm stop` the affected IDs (or `qm shutdown` if they
   respond) — every write now goes to a possibly-corrupt place.
2. `zpool status -v` lists the damaged files/zvols. `qm` disks are zvols; their
   damage is opaque.
3. Restore the affected guests from PBS (`pbs-restore.md`), not from the pool.
4. Only after the data is safe: recreate the pool from `zfs-datasets.sh` guidance
   and restore.

## 4. After recovery

```bash
zpool clear tank              # only once the failing device is gone
zpool status -x               # "pool tank is healthy"
zpool scrub tank              # full integrity pass
systemctl status zfs-scrub-monthly@tank.timer   # confirm the timer is enabled
```

## 5. The two mistakes to avoid

- **Replacing with the wrong device.** `lsblk -o NAME,SIZE,SERIAL,MODEL` before any
  `zpool replace`/`labelclear`. A serial number mismatch has wiped more pools than
  disk failures have.
- **Ignoring `ashift`.** A replacement pool created with `ashift=9` on 4Kn disks
  works, but is permanently slower — recreate with `ashift=12`.

## 6. Record

- SMART output of the failed disk, before it is discarded.
- Resilver duration and the guest impact.
- Whether a scrub would have caught it earlier (if not, fix the scrub schedule).
