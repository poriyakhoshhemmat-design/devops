# Runbook — Ceph or ZFS pool nearly full

**Scope:** writes are slowing, `HEALTH_WARN ... near full osd(s)`, or a ZFS pool is
past 85%. At `full_ratio` Ceph turns the cluster **read-only**; a full ZFS pool can
lock up the host. This is time-boxed, not a maintenance task.

## 1. Find the space, fast

```bash
# Ceph
ceph df detail                # per-pool USED and %USED
ceph osd df tree              # per-OSD utilisation (one hot OSD = a CRUSH problem)
ceph health detail            # which ratio was crossed

# ZFS
zpool list -o name,size,alloc,cap
zfs list -o name,used,refer,compressratio -s used | tail -15
zfs list -t snapshot -o name,used -s used | tail -15       # snapshots pin space

# PVE view
pvesm status; pvesm list rbd-vm | wc -l
```

## 2. Reclaim without deleting anyone's data

| Reclaim action | Command | Risk |
|---|---|---|
| old Ceph snapshots of guests | `rbd snap ls rbd-vm/vm-100-disk-0`, `rbd snap rm ...` | irreversible: check the clone/parent relationship first |
| PVE snapshots | `qm listsnapshot 100`, `qm delsnapshot 100 <name>` | snapshots are not backups; deleting is safe if a backup exists |
| ZFS snapshots | `zfs destroy tank/vm-disks/vm-100-disk-0@snap` | same |
| old PBS dumps on a `dir`/`nfs` storage | `pvesm free <storage>:backup/vzdump-...` | prune first: `pvesm prune-backups <storage>` |
| Ceph staging pool | `ceph df detail` → `backup-staging` usage | only if no dump is mid-copy |
| deleted-but-open files | `lsof +L1` on the node | restart the holder during a window |

If nothing is reclaimable quickly, go to step 3 **before** the ratio is reached.

## 3. Buy headroom (does not need new hardware)

```bash
# Ceph: raise the ratios temporarily, accepting less durability headroom
ceph osd set-nearfull-ratio 0.85
ceph osd set-backfillfull-ratio 0.87
ceph osd set-full-ratio 0.92     # still read-only territory, but later

# Ceph: move data off the fullest OSD if only one is hot
ceph osd reweight-by-utilization 110 5

# ZFS: if a dataset quota/refquota is unrelated, check for a mountpoint surprise
zfs get quota,refquota,reservation -r tank | grep -v none
```

Raising ratios is a **temporary** measure with a date attached. Write it in the
incident log with the deadline, or it becomes the permanent configuration.

## 4. Add real capacity

| Situation | Action |
|---|---|
| Ceph, node with free slots | `pveceph osd create /dev/nvmeXn1` → automatic rebalance |
| Ceph, all slots used | add a node (`pvecm add` + `pveceph`), or add disks and a new CRUSH host |
| ZFS mirror | add another mirror vdev (`zpool add tank mirror ...`) — capacity grows, redundancy unchanged |
| ZFS raidz | **cannot** be expanded by adding disks to the vdev; add a new vdev or rebuild the pool |
| NAS-backed storage | extend the array/dataset; PVE sees the new size after remount |

Never extend a ZFS pool by adding a **single** disk vdev: no redundancy, and its
failure takes the whole pool.

## 5. If Ceph is already read-only

```bash
ceph -s                       # "full osd(s)" and writes failing
# free space by ANY safe means first (snapshots, dumps, staging pool)
# then, and only then, allow writes again by lowering usage below full_ratio
```

`ceph osd set-full-ratio 0.97` will let writes through while still over the old
threshold. That is an emergency valve, not a fix: you are now one allocation away
from an unrecoverable state, and the recovery path involves deleting data from a
degraded cluster.

## 6. Prevent the repeat

- Alert at 75% (plan) and 85% (act) — `storage/scripts/ceph-health.sh` and
  `zfs-health.sh` already exit non-zero past those thresholds.
- Put quotas on `backup`/staging datasets (`zfs-datasets.sh` sets one).
- Audit snapshot retention monthly: snapshots are the most common slow leak.
- Capacity review is a monthly number in `docs/07-operations.md` — do it before it
  is an incident.
