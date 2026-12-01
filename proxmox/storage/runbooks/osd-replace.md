# Runbook — replace a Ceph OSD

**Scope:** one OSD's device failed or is about to (SMART, checksum errors). The
cluster is degraded; you are replacing the disk without taking the node out.

## 0. Confirm and slow the bleeding

```bash
ceph -s                     # how many OSDs down? degraded objects?
ceph osd tree               # which osd.N on which host
ceph health detail | head   # "1 osds down", "X pgs degraded"
ceph osd perf               # is another OSD already struggling?
```

If more than one OSD is down on the same node, stop: you are one failure away from
data loss, and this procedure will make it worse. Prioritise bringing the node back
(and read `pool-full.md` if capacity is the issue).

## 1. Mark it out, keep the data still reachable

```bash
# graceful removal: rebalance first, then take the disk out
ceph osd out osd.7
# watch it drain (this is the slow part; guests keep running)
ceph -w | grep -E 'recovery|osd.7'     # ctrl-c when pg count stabilises
```

If the OSD is **already down** (disk dead), the data is being recovered from
replicas anyway; skip the drain wait and go to step 2 — but watch `ceph -s` for
`pgs incomplete` or `stuck inactive`, which means you lost two copies.

## 2. Remove it from the cluster and the host

```bash
# only when the OSD is out and no PGs reference it (ceph -s shows 0 pgs for it)
ceph osd crush remove osd.7
ceph auth del osd.7
ceph osd rm osd.7

# on the node that owned the OSD
systemctl stop ceph-osd@7
systemctl disable ceph-osd@7
ceph-volume lvm zap /dev/nvme3n1 --destroy      # destructive: correct disk only
```

Verify the device name twice. `ceph-volume lvm zap` on the wrong NVMe is how you
delete a running OSD's pair.

## 3. Add the replacement

```bash
# PVE way (registers it with the right device class and CRUSH host)
pveceph osd create /dev/nvme3n1
# or with an explicit db/wal device for faster metadata:
pveceph osd create /dev/nvme3n1 --db_dev /dev/nvme5n1 --db_size 32G

ceph osd tree                 # new osd.N in, weight 1.0
ceph -s                       # recovery started
```

## 4. Keep it boring during recovery

```bash
ceph config set osd osd_max_backfills 1
ceph config set osd osd_recovery_max_active 2
# if guests still suffer, throttle harder and accept a longer heal:
ceph config set osd osd_recovery_sleep_ssd 0.1
```

Recovery is network and disk bound. On 2×25G storage bonding, a single OSD rebuild
should not be noticeable for guests; if it is, the storage network is oversubscribed
or the MTU is wrong (`docs/02-network-design.md`).

## 5. Verify

```bash
ceph -s                       # HEALTH_OK, 0 degraded objects
ceph osd df tree              # new OSD's utilisation tracks its peers
ceph health detail            # no 'pgs not deep-scrubbed' backlog left behind
```

If the new OSD is *much* fuller than the others, `ceph osd reweight-by-utilization`
— but investigate why (a small disk, a different device class, a CRUSH rule that
ignores it).

## 6. Record

- Which device failed, and its SMART evidence (`smartctl -a` before wiping).
- How long recovery took, and whether guests noticed.
- Whether any PG went `incomplete` (if yes, that is a real data event — write it up).
