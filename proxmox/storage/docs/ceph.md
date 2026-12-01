# Ceph on Proxmox VE

Ceph is the only storage in this collection that gives you **live migration and
HA restart together**: the guest's disk is reachable from every node, so a
failing node costs a restart rather than a restore.

It is also the storage that punishes you for ignoring its rules — full pools go
read-only, MTU mismatches look like random slowness, and one unbalanced OSD
saturates the whole cluster during recovery.

## Daemons and quorum

| Daemon | Count | Job | Failure impact |
|---|---|---|---|
| `mon` | 3 (one per node) | cluster map, quorum | lose 2 → cluster unusable for writes; 1 → fine |
| `mgr` | 2 (active/standby) | metrics, dashboard, modules | no data impact, lose visibility |
| `osd` | 1 per device, 3–9+ | store objects, replicate | an OSD down → recovery; a node down → 1/3 of data needs re-replication |
| `mds` | only for CephFS | metadata | irrelevant unless you export CephFS |

```bash
pveceph status            # PVE's wrapper around ceph -s
ceph -s                   # authoritative: quorum, PGs, recovery, capacity
ceph health detail        # every HEALTH_WARN with the reason
ceph mon stat
```

**The PVE-specific rule:** create Ceph through `pveceph` (`pveceph init`,
`pveceph mon create`, `pveceph osd create`), not with the upstream `ceph-deploy`
or `cephadm`. PVE owns the package versions and the systemd units; mixing
orchestrators breaks upgrades.

## Pool design

One pool per purpose. Pools are cheap; mixing workloads in one pool means you
cannot tune replication, PG counts or CRUSH placement for either.

```bash
# config/ceph-pools.sh creates these, idempotently
ceph osd pool create rbd-vm      64 64      # guest disks: latency sensitive
ceph osd pool create rbd-k8s     64 64      # PVCs for the k8s cluster
ceph osd pool create backup-staging 32 32   # transient, before PBS pickup

ceph osd pool application enable rbd-vm rbd
ceph osd pool set rbd-vm size 3
ceph osd pool set rbd-vm min_size 2          # stays writable with 1 OSD down
ceph osd pool set rbd-vm pg_autoscale_mode on
```

| Parameter | Value | Why |
|---|---|---|
| `size` | 3 | tolerates one OSD/node loss with `min_size=2` still writable |
| `min_size` | 2 | with `min_size=2` a single OSD loss does not block I/O; with `min_size=3` it does |
| `pg_num` | start 64, autoscale on | too few PGs → hot OSDs; too many → recovery storms |
| `pg_autoscale_mode` | `on` | Ceph rebalances PG counts as the cluster grows |
| `nosizechange` | leave off | not a substitute for monitoring capacity |

PG rules of thumb, for when autoscale is not available: total PGs ≈
`(OSDs × 100) / replicas`. With 9 OSDs and `size=3`, that is ~300 PGs total
across all pools — not 300 per pool. Exceeding it slows peering and recovery.

## CRUSH: failure domains and device classes

Default CRUSH places the three replicas on three different **hosts**. That is
exactly what you want with 3 nodes: one node can die and every PG still has two
copies. Confirm it, don't assume it:

```bash
ceph osd tree                       # host -> OSD mapping, weights
ceph osd crush rule dump rbd-vm     # which failure domain the rule uses
ceph osd getcrushmap -o /tmp/cm     # export, inspect, re-inject only if needed
```

| Situation | CRUSH action |
|---|---|
| replicas landing on one host | fix `failure-domain` to `host` in the pool's rule |
| NVMe + HDD in one cluster | `device class` per pool so VMs never land on HDDs |
| one OSD much fuller | `ceph osd reweight-by-utilization`, then investigate why |
| adding a node | `ceph osd reweight`/`crush reweight` gradually — a sudden 30% rebalance will saturate the network |

## Everyday maintenance

```bash
# scrub (light, default weekly; deep scrub monthly)
ceph osd pool ls detail | grep scrub
ceph osd set noscrub && ceph osd set nodeep-scrub     # during known-heavy periods
ceph osd unset noscrub && ceph osd unset nodeep-scrub

# before rebooting a node (stop rebalancing churn for ~30 min)
ceph osd set noout
systemctl reboot
ceph osd unset noout

# recovery throttling when the cluster is too busy to serve guests well
ceph config set osd osd_max_backfills 1
ceph config set osd osd_recovery_max_active 2
ceph config set osd osd_recovery_sleep_hdd 0.2
```

`noout` during a maintenance window is the single most important habit: without
it, a 10-minute reboot triggers a full rebalance of 1/3 of your data and the
cluster spends hours healing a node that came back in 10 minutes.

## What the health warnings actually mean

| Warning | Meaning | Action |
|---|---|---|
| `HEALTH_WARN ... pgs not deep-scrubbed in time` | scrub backlog | raise `osd_scrub_load_threshold`, or accept and schedule |
| `... 1/3 objects degraded` | an OSD/node is out; two copies left | restore the OSD, throttle recovery, do not "fix" by adding nodes |
| `... near full osd(s)` | >85% used | delete old snapshots/guests or add OSDs **now**, not at 95% |
| `... slow ops` | OSDs not committing in time | `ceph osd perf`, check disk latency and cluster-network saturation |
| `... clock skew` | NTP drift between MONs | fix chrony; Ceph auth is time sensitive |
| `... application not enabled on pool` | missing `pool application enable` | cosmetic but hides the pool from `ceph df` |

Capacity planning is in `README.md`; the operational number is `ceph df detail`
— `%USED` per pool and `MAX AVAIL`, not the raw GiB.

## Snapshot and clone semantics

```bash
rbd snap create rbd-vm/vm-100-disk-0@pre-upgrade
rbd snap ls rbd-vm/vm-100-disk-0
rbd snap rm rbd-vm/vm-100-disk-0@pre-upgrade
```

- Snapshots are free until the image diverges; a 100 GiB image with 5% churn
  costs ~5 GiB per snapshot.
- PVE's `qm snapshot` on RBD is fast (metadata only) but **not** a backup: the
  data still lives on the same OSDs.
- `qm clone` from a snapshot is copy-on-write — a template + 20 clones costs
  almost nothing until they diverge.
- Deleting a snapshot while it is a clone's parent blocks (`rbd snap rm` fails);
  flatten the clone first (`qm clone` already does this on full clones).

## Failure drills worth running quarterly

| Drill | Command | Expected |
|---|---|---|
| kill one OSD | `systemctl stop ceph-osd@3` | `HEALTH_WARN`, PGs degraded, guests keep running |
| reboot a node | `ceph osd set noout` → reboot → `unset noout` | no rebalance storm, recovery in minutes |
| simulate a host loss | `ceph osd out 3 6 9` (the node's OSDs) | degraded but writable; runbook step is `unset noout` + back in |
| full-pool behaviour | never | if you must know, test on a lab cluster: `full_ratio` is read-only, not "slow" |

After every drill: `ceph -s` until `HEALTH_OK`, and note the recovery duration —
that number is your real RTO, not the one in the plan.
