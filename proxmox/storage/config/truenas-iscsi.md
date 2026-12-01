# TrueNAS (or any ZFS NAS) ↔ Proxmox VE: the settings that must agree

These are the NAS-side values that match `storage/config/storage.cfg` and the
network plan in `docs/02-network-design.md`. Getting them wrong shows up as
"Proxmox iSCSI is slow and the NAS dashboard looks idle".

## NFS export for ISO / templates / dumps

| Setting | Value | Why |
|---|---|---|
| Dataset | `tank/pve-files`, `sync=standard`, `atime=off`, `recordsize=128k` | `sync=always` adds a round trip to every guest write behind NFS |
| Export path | `/mnt/tank/pve-files` | must match `storage.cfg` `export` |
| Access | PVE node IPs, `rw,sync,no_subtree_check,sec=sys` | `async` risks loss on NAS crash; subtree_check breaks renames |
| `maproot` / `root_squash` | map root to a user that owns the dataset, or disable squash for the PVE subnet | otherwise qcow2 files become unreadable after a reboot |
| MTU | 9000 on the storage interface **and** the switch port | jumbo mismatch = silent blackhole |

## iSCSI zvol for VM disks

| Setting | Value | Why |
|---|---|---|
| zvol `volblocksize` | **16k** | matches PVE's default; 128k causes read-modify-write on every 4k guest write |
| zvol `sync` | `standard` (or `disabled` only with a UPS you trust) | `always` serialises every write |
| zvol `sparse` | optional | thin provisioning: monitor like any thin pool |
| Extent type | **block** extent on the zvol, not file extent | a file extent adds a filesystem under a filesystem |
| Target | one target per PVE node group, initiators = that node's IQNs | clean ACLs; one path set per node |
| Portals | one per NIC/VLAN, both on the storage network | multipath needs two independent paths |
| CHAP | per initiator | iSCSI is unauthenticated by default |
| `hardware acceleration`/`AIO` | leave default (`AIO`) | `io_uring`/AIO is fine on modern TrueNAS |

## PVE side, matching values

```bash
# discover + login (PVE does this when you add the storage via the UI)
iscsiadm -m discovery -t sendtargets -p 10.40.40.10
iscsiadm -m node -T iqn.2026-01.lab.nas:pve1 -l

# multipath must see both paths before you build LVM on it
multipath -ll
# 36001405... dm-3 NETAPP,LUN C-Mode
#   \_ 1:0:0:1 sdb 8:16 active ready running
#   \_ 2:0:0:1 sdc 8:32 active ready running

# then on the mpath device only
pvcreate /dev/mapper/36001405...
vgcreate pve-iscsi /dev/mapper/36001405...
lvcreate -T -L 90%FREE pve-iscsi -n data
```

`storage.cfg` entry (in `storage/config/storage.cfg`, commented):

```ini
lvmthin: nas-iscsi-thin
        vgname pve-iscsi
        thinpool data
        content images,rootdir
```

## Verification before you trust it

```bash
# path redundancy: pull one cable / disable one portal and keep writing
ping -M do -s 8972 -c3 10.40.40.10
fio --name=rw --rw=randrw --bs=16k --iodepth=32 --size=4G \
    --time_based --runtime=60 --filename=/dev/mapper/36001405... --direct=1
```

The `fio` result with one path down should be roughly half the two-path result —
if it drops to zero, multipath is not working and the LUN was never redundant.

## Failure modes specific to this pairing

| Symptom | Cause | Fix |
|---|---|---|
| LUN disappears after a NAS reboot | no multipath, or `replacement_timeout` too short | enable multipath, raise timeout to ~120 s |
| `iSCSI login failed: authorization failure` | CHAP secret or initiator group mismatch | fix the initiator IQN on the NAS, not the password |
| throughput 10× lower than expected | zvol `volblocksize=128k` for random 4k I/O, or MTU mismatch | recreate the zvol at 16k (destructive) and fix MTU |
| NFS writes slow only under load | `sync=always` on the dataset | `sync=standard` |
| guest disk read-only after NAS maintenance | NFS export re-created, stale handle | remount and restart the guest |
