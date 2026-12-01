# Runbook — NFS stale handle / NAS outage

**Scope:** guests on NFS-backed storage hang, `pvesm status` shows the storage
inactive, `dmesg` shows `nfs: server not responding` or `stale file handle`.

## 1. Confirm it is the NAS, not PVE

```bash
showmount -e nas.lab.internal          # exports reachable?
ping -M do -s 1472 -c3 nas.lab.internal   # MTU path (8972 if the export is jumbo)
systemctl status pvedaemon pve-cluster | head -20
dmesg | grep -i nfs | tail -10
mount | grep /mnt/pve
```

| Evidence | Conclusion |
|---|---|
| `showmount` times out | NAS or network down → wait for it, do not remount under load |
| `showmount` works, `mount` shows `stale` | export was re-created → remount (step 3) |
| works from node A, not node B | node B's VLAN/MTU/route → `docs/02-network-design.md` |
| all guests on that storage slow, host fine | NAS is overloaded (disk, CPU, or tiny MTU path) |

## 2. Protect the guests

Guests with NFS-backed **disks** (`images`) will block in I/O and usually become
unresponsive; guests with only ISOs/templates on NFS are unaffected.

```bash
qm list | grep running
qm status <id>                        # 'running' with unresponsive console?
# if the mount is truly dead and the guest is only waiting on it:
qm stop <id>                          # last resort: a blocked guest can hold the task queue
```

`hard` mounts (as configured) never return I/O errors — they wait forever. That is
correct for VM disks and the reason a NAS must not be a single point of failure.

## 3. Remount after the NAS is back

```bash
# 1. no guest should be writing
qm stop <affected-ids>
mount | grep nas-files
umount -f /mnt/pve/nas-files || umount -l /mnt/pve/nas-files   # -f: force, -l: lazy
mount -a
mount | grep nas-files                                        # is it back?
# 2. validate before starting guests
ls -l /mnt/pve/nas-files/dump | tail -3
touch /mnt/pve/nas-files/.pve-write-test && rm /mnt/pve/nas-files/.pve-write-test
# 3. start guests one at a time, watching dmesg
qm start <id>
```

A lazy (`-l`) unmount leaves the kernel attached until the last reference dies;
after it, the mount is stale for anything still running — restart those guests.

## 4. If the NAS is going away for a while

| Option | Action |
|---|---|
| restore from PBS onto local/ceph storage | `qm restore` and repoint the guest |
| keep running on NFS without snapshots | acceptable short-term, unacceptable long-term |
| move the storage definition | `pvesm set nas-files --disable 1` so PVE stops trying it |

## 5. Prevent the repeat

- Multipath (iSCSI) or an HA NFS pair — one controller is one outage.
- `hard` mounts + generous `timeo`, never `soft` for VM disks.
- Monitor the export from outside the NAS (`showmount` probe in
  `observability/prometheus-stack`, or a blackbox TCP check on 2049).
- Keep a PBS copy of everything on the NAS-backed storage; that is what you restore
  while the NAS is being fixed.

## 6. Record

- Duration, guests affected, whether any guest had to be force-stopped (and its
  filesystem check result afterwards).
- The root cause on the NAS side (reboot, controller failover, network) — a pattern
  of "controller failover every ~30 days" is a firmware or multipath bug, not
  bad luck.
