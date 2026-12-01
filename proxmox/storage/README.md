# storage — Ceph, ZFS and NAS on Proxmox VE

Three storage models, three different jobs. Most Proxmox pain comes from picking
one and forcing it to do all three.

```
        shared across nodes          single node               bulk / archive
        ┌───────────────┐         ┌──────────────┐          ┌──────────────┐
        │  Ceph (RBD)   │         │  ZFS (local) │          │  NAS         │
        │  replica 3    │         │  mirror/raidz│          │  NFS / iSCSI │
        │  live migrate │         │  pvesr sync  │          │  snapshots   │
        │  HA restart   │         │  fastest I/O │          │  cheap GiB   │
        └───────────────┘         └──────────────┘          └──────────────┘
             HA + scale              speed, 1–2 nodes          capacity, shared files
```

## Decision matrix

| Requirement | Use | Why not the others |
|---|---|---|
| Guests must restart on another node after a failure (HA) | **Ceph RBD** | ZFS is node-local; a NAS is one more single point of failure |
| Live migration without copying disk | **Ceph RBD** or an HA NAS | `pvesr` + local ZFS works but copies the disk delta each migration |
| One or two nodes, no shared storage budget | **ZFS mirror/raidz + `pvesr`** | Ceph needs 3 nodes and 3× replication to make sense |
| Highest possible IOPS for one VM | **local NVMe ZFS mirror** | Ceph adds network round trips; a NAS adds a switch hop |
| ISO/templates, PBS target, bulk archive | **NAS (NFS)** | Ceph for ISOs wastes OSDs; ZFS can't be shared |
| Snapshots that survive losing a node | **Ceph RBD** or array-level NAS snapshots | ZFS snapshots die with the chassis |
| Backups | **Proxmox Backup Server** | snapshots are not backups: same array, same failure domain |

The honest summary: **Ceph for HA, ZFS for speed on few nodes, NAS for capacity —
and PBS for the thing you actually restore.**

## Capacity math before you build

Replication and parity consume raw capacity. Do this arithmetic *before*
creating pools, because resizing a Ceph cluster by adding nodes is easy and
resizing a ZFS raidz vdev is not.

| Layout | Raw → usable | Notes |
|---|---|---|
| Ceph, `size=3` | raw × 0.33 | plus ~15–20% headroom below `full_ratio` |
| Ceph, `size=2` | raw × 0.5 | only with a third site for tie-break; loses the "2 failures" story |
| ZFS mirror (2-way) | raw × 0.5 | fastest rebuild (copies only the mirrored half) |
| ZFS raidz1 (4 disks) | raw × 0.75 | one disk of parity; slow rebuild, risky with large disks |
| ZFS raidz2 (6 disks) | raw × 0.67 | two disks of parity; the sane default above 4 TB/disk |
| NFS on raidz2 | same as ZFS | plus snapshot space you must reserve |

Rule that saves outages: keep every pool below **80% used**. Ceph degrades to
read-only at `full_ratio` (95%) and a full ZFS pool is unrecoverable without
deleting data from a shell.

## Contents

| Document | Scope |
|---|---|
| [`docs/ceph.md`](docs/ceph.md) | MON/MGR/OSD layout, pool and PG design, CRUSH failure domains, scrub policy, flags for maintenance, recovery behaviour, capacity planning in GiB |
| [`docs/zfs.md`](docs/zfs.md) | mirror vs raidz, `ashift`, `recordsize`/`volblocksize`, ARC, datasets per content type, `pvesr` replication, scrub and resilver |
| [`docs/nas.md`](docs/nas.md) | NFS vs iSCSI vs SMB, what Proxmox actually supports, multipath, jumbo frames, TrueNAS specifics, snapshot caveats |
| [`runbooks/`](runbooks) | OSD replacement, pool-full emergency, ZFS degraded pool, NFS stale handles |

## Configs and scripts

| File | Purpose |
|---|---|
| `config/storage.cfg` | `/etc/pve/storage.cfg` with `dir`, `zfspool`, `rbd`, `nfs`, `pbs` entries and content restrictions |
| `config/ceph-pools.sh` | pool + CRUSH rule creation, idempotent, with the `size=3/min_size=2` reasoning in comments |
| `config/zfs-datasets.sh` | dataset layout with `ashift`, `compression`, `recordsize`, `xattr`, grouped per content type |
| `config/truenas-iscsi.md` | the TrueNAS-side settings that match the PVE side (zvol block size, extents, portals, CHAP) |
| `scripts/ceph-health.sh` | `ceph -s` parsed into: health, PG states, OSD up/in, capacity %, slow ops, scrub age |
| `scripts/zfs-health.sh` | pool state, capacity, scrub age, resilver progress, error counters |
| `scripts/storage-report.sh` | one table: every PVE storage, type, shared?, capacity, and the newest backup per guest |

## Verification

```bash
make validate     # shellcheck scripts, sanity-check the config templates
make audit        # run the read-only health scripts (needs a cluster)
```

The scripts are read-only by design: they never `set` a Ceph flag, never `scrub`,
never touch a dataset. Anything that changes state lives in the runbooks, where
it is written as a decision with an order of operations.
