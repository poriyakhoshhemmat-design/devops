# ZFS on Proxmox VE

ZFS is the storage you pick when you have **one or two nodes** and want the
fastest local I/O with cheap, correct snapshots — and the one that punishes a
wrong `ashift` or a missing scrub for years.

It is node-local: no HA restart, no live migration without copying. That is the
trade — speed and integrity per node, instead of shared availability.

## Pool layout: mirrors or raidz?

| Topology | Usable of raw | Rebuild cost | Choose when |
|---|---|---|---|
| 2-way mirror (2 disks) | 50% | copies 1 disk, fast | VM disks, databases, anything latency-bound |
| 2× 2-way mirrors (4 disks) | 50% | 1 disk per mirror, fast | best IOPS/GB for VMs; the usual PVE choice |
| raidz1 (4–5 disks) | ~75–80% | **whole vdev** read on rebuild | capacity tier, not VM disks |
| raidz2 (6–10 disks) | ~67–80% | whole vdev, two-disk tolerance | archive/backup tier where disks are large |
| raidz3 | ~60–75% | slowest | very large disks, no failure budget |

```
raw 4 × 1.92 TB = 7.68 TB
  mirror pairs : 3.84 TB usable
  raidz1       : ~5.6 TB usable   (not recommended for VM images)
  raidz2 (6)   : ~4.6 TB from 6 disks
```

Rule that matters at 2 a.m.: **a resilver of raidz reads the entire vdev**, so a
4-disk raidz1 with 8 TB disks may take half a day during which a second failure is
fatal. Mirrors rebuild only what they copied.

## Create it right the first time

```bash
# 4-disk mirror pair pool for VM images (1.92 TB NVMe example)
zpool create -o ashift=12 -O compression=lz4 -O atime=off -O xattr=sa \
      -O dnodesize=auto tank mirror /dev/nvme0n1 /dev/nvme1n1 \
                              mirror /dev/nvme2n1 /dev/nvme3n1

# the datasets PVE will use
zfs create -o volblocksize=16k tank/vm-disks      # zvols for VM disks
zfs create -o recordsize=1M  -o compression=zstd tank/iso
zfs create -o recordsize=128k tank/backup
zfs create tank/templates
```

| Setting | Why this value |
|---|---|
| `ashift=12` | 4 KiB sectors. `ashift=9` on a 4Kn/512e disk costs write amplification forever, and it cannot be changed later |
| `volblocksize=16k` | PVE's zvol block size; 8k suits small random I/O, 16k is the balanced default, 64k+ for backup/streaming |
| `recordsize=128k` (datasets) | file storage (ISO, backups); 1M for streaming writes, 16k for many small files |
| `compression=lz4` | free CPU headroom, ~1.5–2.5× on VM images, almost no latency cost |
| `atime=off` | every read otherwise becomes a write |
| `xattr=sa` | extended attributes in inodes — required for `posixacl` and much faster |
| `dedup=off` | in-band dedup costs GiB of RAM per TiB and will destroy latency on a hypervisor |
| `sync=standard` | `always` doubles fsync latency; `disabled` loses data on power loss — both are decisions, not defaults to change casually |

## ARC, memory and the guest interaction

ZFS's cache (ARC) is host memory that guests cannot use. On PVE that interaction
is the usual source of "my VM is slow and nothing is wrong":

```bash
arc_summary | head -20               # zfs_tools (apt install zfs-tools)
cat /proc/spl/kstat/zfs/arcstats | grep -E 'size|c_max'
```

| Situation | Symptom | Fix |
|---|---|---|
| ARC grows and guests swap | guest latency spikes under load | cap ARC: `echo <bytes> > /sys/module/zfs/parameters/zfs_arc_max` (persist in `/etc/modprobe.d/zfs.conf`) |
| ARC too small | constant disk reads, low hit rate | raise `zfs_arc_max`, reduce overcommit |
| `zfs_arc_meta_limit` pressure | `arc_meta` near limit, poor hit rate | raise meta limit or add RAM |
| KSM + ARC on one host | CPU and memory churn | pick one dedupe strategy per host |

Sizing rule for PVE: `zfs_arc_max ≈ RAM − (sum of guest RAM × 1.0) − 4 GiB`. Do
not rely on the 50%-of-RAM default on a hypervisor.

## Snapshots and PVE

| Storage type | PVE snapshot | Notes |
|---|---|---|
| `zfspool` | yes, instant | zvol snapshot; space grows with divergence |
| `dir` on a ZFS dataset | yes (via qcow2 inside), slower | file-level, `dir` snapshots are a file copy in older versions |
| `lvmthin` | yes, instant | thin snapshots; watch pool fullness |
| thick LVM | **no** | `raw` on a full LV cannot snapshot — a classic surprise |

```bash
qm snapshot 100 pre-upgrade --description "before PVE 8.x"
qm listsnapshot 100
zfs list -t snapshot -o name,used -s used | tail   # what is actually pinned
```

A snapshot is not a backup: it lives on `tank`, so losing `tank` (or a disk pair)
loses every snapshot on it.

## `pvesr`: ZFS replication between nodes

```bash
pvesr create-local-job 100-0 pve2 --schedule "*/15" --rate 50 --enabled 1
pvesr status
pvesr run --id 100-0          # force now
```

How it works: PVE creates a ZFS snapshot, `zfs send -I` the delta to the peer,
and keeps the last `N` snapshots on both sides.

| Property | Reality |
|---|---|
| Granularity | 15 min default → up to 15 min of data loss on failover |
| Scope | per guest disk, to **one** target node (2 nodes: perfect; 3 nodes: pick one) |
| Direction | one-way, from the guest's current node |
| Failover | manual: `qm migrate 100 pve2 --online` after the node is declared dead |
| Corruption | replicated too — it is a copy, not a backup |

`pvesr` is what makes a **2-node** cluster able to restart HA guests: node A's
guest can start on node B with the last replicated state.

## Scrubs, trim, and integrity

```bash
zpool status -x               # anything wrong?
zpool scrub tank              # monthly; it is I/O heavy but not dangerous
zpool status tank             # look at "scan:" line for last scrub result
zfs get all tank | grep -i -E 'trim|autotrim'
```

| Task | Frequency | Notes |
|---|---|---|
| scrub | monthly (cron or systemd timer) | detects and repairs using redundancy |
| TRIM | `discard=on` on the guest disk + `autotrim=on` | without it, a thin pool slowly stops reclaiming |
| SMART | quarterly long test | ZFS notices checksum errors, not a dying spindle |
| `zpool status -v` after errors | every error | checksum errors mean a disk or cable, not "ZFS being weird" |

## Replacing a disk

```bash
# mirror member
zpool offline tank /dev/nvme1n1
# physical replace, then
zpool replace tank /dev/nvme1n1 /dev/nvme4n1
zpool status tank        # watch resilver progress

# not a member any more? clear the label first
zpool labelclear /dev/nvme1n1
```

On raidz, replace the same slot and let it resilver while watching latency — the
pool stays online, but guest I/O competes with the rebuild.

## Common mistakes that look like bugs

| Mistake | Symptom |
|---|---|
| `ashift=9` on 4Kn disks | pool works, writes are 2–4× slower forever |
| `dedup=on` "because it seemed useful" | GiB-scale RAM use, latency cliffs, no way back without rebuild |
| stacking ZFS on a RAID controller's RAID | double parity, no direct disk access, SMART blind |
| filling a pool past 90% | massive fragmentation, writes slow down dramatically |
| no `autotrim`/`discard` | thin pools and zvols never shrink |
| ARC unlimited | guest memory pressure, mysterious OOM kills |
| snapshots kept "for safety" | pool fills, then writes fail |

## Health script

`../scripts/zfs-health.sh` prints pool state, capacity, last scrub, resilver
progress and error counters for every pool — the same information `zpool status`
gives, but in one line per pool for dashboards and `cluster-audit.sh`.
