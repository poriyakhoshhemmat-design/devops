# NAS on Proxmox VE: NFS, iSCSI and SMB

A NAS is the right answer for **capacity, shared files and archives**, and the
wrong answer for the only copy of a running database. This document covers what
Proxmox actually supports, how each protocol behaves under PVE, and where the
sharp edges are.

## What PVE supports

| Protocol | PVE storage type | Content types | Snapshots from PVE | Notes |
|---|---|---|---|---|
| NFS (v3/v4.x) | `nfs` | images, rootdir, iso, vztmpl, backup, snippets | no (array-side only) | most flexible; file-level locking; watch stale handles |
| iSCSI | `iscsi` (direct) or `lvm` on top | images | direct: no; LVM: no | LUN per VM; needs multipath for HA |
| iSCSI + LVM-thin | `lvmthin` over iSCSI | images, rootdir | yes | thin snapshots; single target = SPOF |
| SMB/CIFS | `cifs` | iso, vztmpl, backup, snippets (not `images` for VMs) | no | credentials in storage.cfg; not for running guests |
| PBS datastore | `pbs` | backup | n/a | the recommended backup target |

The blunt guidance: **NFS for shared files and ISOs, iSCSI for block devices,
PBS (on its own disks) for backups, and never SMB-backed VM disks.**

## NFS

```ini
# /etc/pve/storage.cfg
nfs: nas-files
        export /volume1/pve
        path /mnt/pve/nas-files
        server nas.lab.internal
        content iso,backup,vztmpl,snippets
        options vers=4.2,hard,noatime
        prune-backups keep-daily=7,keep-weekly=4
```

| Mount option | Why |
|---|---|
| `vers=4.2` | server-side copy, better locking; v3 only if the NAS is ancient |
| `hard` | retries forever on server loss. `soft` returns I/O errors to guests and corrupts them — never for VM disks |
| `noatime` | avoids a write per read |
| `nconnect=4` (Linux 5.3+) | parallel TCP streams for throughput; helps big sequential restores |
| `timeo/retrans` | leave defaults with `hard`; tuning them badly turns an outage into corruption |

Failure behaviour that surprises people:

- **Stale NFS handle** after a NAS reboot or failover: the mount is dead even
  though the server is back. `umount -f /mnt/pve/nas-files && mount -a`, then
  restart guests that had disks open. Avoid it with an HA pair and multipath.
- **A single NAS is a single point of failure** no matter how good its RAID is.
  If guests run from it, its availability *is* your availability.
- **NFS file locking over a flaky link** hangs `qm` operations that touch the
  volume; the task log shows the operation waiting, not failing.

## iSCSI

Two shapes, both common:

```
PVE node ──iscsi──▶ LUN 0 ──▶ LVM (or LVM-thin) ──▶ VM disks
PVE node ──iscsi──▶ LUN n (one per VM) ──▶ raw disk  (no snapshots possible)
```

```bash
# discover and log in (PVE adds this to storage.cfg automatically)
iscsiadm -m discovery -t sendtargets -p nas.lab.internal
iscsiadm -m node -T iqn.2026-01.lab.nas:pve -l

# multipath: two portals, one LUN
apt install multipath-tools
cat /etc/multipath.conf   # in this directory
systemctl restart multipathd
multipath -ll             # each LUN must show 2 active paths
```

| Requirement | Why it is not optional |
|---|---|
| Two portals on different switches | one cable/switch failure otherwise takes the LUN offline |
| `multipathd` with `path_grouping_policy multibus` | failover instead of I/O errors |
| CHAP (or better, per-initiator ACLs) | iSCSI is unauthenticated by default |
| `node.session.timeo.replacement_timeout` tuned | too short = errors during a port flap; too long = hung guests |
| zvol `volblocksize` 16k on the NAS side | matches PVE's expectations, avoids read-modify-write |

Multipath + LVM: the LV lives on the `/dev/mapper/mpathX` device, never on
`/dev/sdX`. If you built it on `/dev/sdX`, a path failover loses the volume.

## SMB / CIFS

Supported for `iso`, `vztmpl`, `backup`, `snippets` — **not** for VM disks:

- SMB has no POSIX semantics: no `O_DIRECT`, no proper sparse files, no locking
  that a hypervisor can trust.
- PVE mounts it with credentials from `storage.cfg` (in `/etc/pve/priv/`) —
  that is why the password shows as a hash in the UI.
- Fine for a Windows-adjacent file share used for ISOs, or for a `vzdump` target
  when NFS is unavailable.

## TrueNAS specifics (the common pairing)

| Side | Setting | Reason |
|---|---|---|
| NAS dataset (NFS) | `sync=standard`, `atime=off`, `recordsize=128k` | `always` adds latency to every guest write behind NFS |
| NAS zvol (iSCSI) | `volblocksize=16k`, `sparse` optional, `sync=standard` | matches PVE's block size; `sparse` needs monitoring like any thin pool |
| iSCSI extent | block extent on the zvol, **not** file extent | file extents add a filesystem layer under a filesystem |
| iSCSI target | one target per host group, initiator groups per PVE node | clean ACLs, one path set per node |
| Portals | one per NIC/VLAN, both on the storage network | multipath needs two independent paths |
| MTU | 9000 on both NAS NICs and PVE bond1 **end to end** | a mismatch silently blackholes 9k frames |
| NFS export | `rw,sync,no_subtree_check,sec=sys` for PVE | `async` risks data loss on NAS crash; `root_squash` breaks qcow2 ownership |

Quick test before trusting it:

```bash
# from every PVE node, to the NAS on the storage VLAN
ping -M do -s 8972 -c3 nas.lab.internal
dd if=/dev/zero of=/mnt/pve/nas-files/test bs=1M count=2048 conv=fsync
fio --name=randrw --rw=randrw --bs=16k --iodepth=32 --size=4G --time_based --runtime=60 \
    --filename=/mnt/pve/nas-files/fio-test --direct=1
```

The `fio` number, not the `dd` number, is what your guests will feel.

## Capacity, snapshots and the backup rule

| Concern | Guidance |
|---|---|
| snapshots | array/ZFS snapshots on the NAS are convenient and free — and they are **not** backups: same box, same failure domain, and a compromised NAS can delete them |
| thin LUNs/datasets | monitor like any thin pool; overprovisioning is how NAS arrays fill at 3 a.m. |
| retention | keep NAS snapshots for user-facing "oops" recovery, PBS for real restores |
| PBS on the NAS | possible but I/O heavy (GC re-reads chunks); prefer local disks for the datastore, and only put PBS on the NAS if you accept slower GC/verify |
| growth | the NAS grows by adding disks; a Ceph/ZFS pool growing is a rebuild — plan capacity for the NAS worst case |

## Failure modes and what they look like

| Symptom | Cause | Response |
|---|---|---|
| `pvesm status` shows `inactive` | NFS export not answering, iSCSI target logged out | fix the server first; do not remount under a running guest |
| guests hang on I/O, host log shows `nfs: server not responding` | NAS reboot/failover | wait for the server, `umount -f` + `mount -a`, restart affected guests |
| `device-mapper: multipath: ... path down` | one iSCSI path lost, LUN still online | fix the path; no guest impact if multipath is configured |
| `Cannot open ...: stale file handle` | NFS handle invalidated by export re-create | remount; avoid re-creating exports under running guests |
| LVM commands hang | iSCSI session dead, no multipath, `udev` waiting | `iscsiadm -m session -R`, check `multipath -ll`, reboot worst case |
| restore/backup 5× slower than expected | NAS on 1 GbE or SMB with a small MTU | fix the link, use NFS/multipath, or move the datastore local |

## When a NAS is the wrong answer

- Running production databases from NFS: every commit becomes a network round
  trip plus the NAS filesystem's own fsync.
- A single NAS controller for guests that need HA: you have moved the SPOF, not
  removed it.
- Using the NAS as the only backup target: it shares power, network and often
  credentials with the thing it backs up. PBS + offsite sync is the pattern in
  `docs/04-backup.md`.
