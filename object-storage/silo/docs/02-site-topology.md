# 02 — Site topology: one silo per site, sized in GiB

The silo is a 4-node cluster at each site. Each node is storage-only: no guests,
no Ceph, no workloads. That separation is the point — it keeps object I/O off the
hypervisor network and makes "the silo is full" a capacity problem instead of a
platform outage.

## Node and drive layout

```
per node:  4 × 16 TB SATA/SAS (JBOD, one filesystem per drive)
           1 × small SSD for the OS (not in the data path)
           2 × 25 GbE (LACP) on the storage VLAN

per site:  4 nodes × 4 drives = 16 drives = 256 TB raw
           erasure sets of 8, EC:4+4  →  128 TB usable  →  ~102 TB at the 80% target
```

| Decision | Why |
|---|---|
| 4 nodes, not 3 | with 16 drives and 8-drive sets, 3 nodes gives uneven drive distribution; 4 divides cleanly (4 drives per node, 2 per set) |
| 16 TB drives | 8-drive sets keep heal time reasonable: a rebuilt set reads ~7 × 16 TB worst case |
| same drive size everywhere | mixed sizes waste capacity per set and unbalance heal |
| one filesystem per drive, no RAID | erasure coding is the redundancy; RAID hides which drive is failing |
| XFS (or ext4) with `noatime` | MinIO's supported filesystems; `noatime` avoids a write per read |

## Storage filesystem setup (per node)

```bash
# example: /dev/sdb..sde are the four data drives, no RAID, no LVM
for d in /dev/sdb /dev/sdc /dev/sdd /dev/sde; do
  mkfs.xfs -f -L "silo-$(basename "$d")" "$d"
done
mkdir -p /srv/silo/{1,2,3,4}
# fstab: noatime, and never put these under an overlay/container volume
# /dev/sdb /srv/silo/1 xfs defaults,noatime,nodiratime 0 2

# per-node env: drives, not mounts with subdirectories
# MINIO_VOLUMES="/srv/silo/1 /srv/silo/2 /srv/silo/3 /srv/silo/4"
```

## Network plan

| VLAN | Use | MTU | Notes |
|---|---|---|---|
| 60 `silo` | S3 API to applications (443) + internal node-to-node | 9000 | jumbo end-to-end on the silo ports and switch |
| 61 `silo-mgmt` | `mc admin`, metrics, SSH, OS updates | 1500 | no application traffic |
| — | replication to the other site | — | **over the WireGuard tunnel, API only** — never internal node traffic |

| Rule | Reason |
|---|---|
| silo is **not** reachable from the internet | every public object bucket is a mistake waiting to be indexed |
| applications reach it by name (`s3.lab.internal`), never by node IP | node replacement must not require app changes |
| node-to-node traffic on an untagged/jumbo VLAN, not through the L3 firewall | reconstruction reads are the largest flows in the system |
| management VLAN separate from data | `mc admin` and OS updates should never starve S3 traffic |
| replication uses the S3 API over the tunnel | it is the only supported path for site replication, and it is resumable |

MTU discipline is the same as the Ceph network: 9000 on the silo NICs **and** the
switch ports, verified with `ping -M "do" -s 8972` between every pair of nodes.
One 1500-MTU port in the path makes large PUTs crawl, not fail.

## TLS and the name clients use

```
client ──443──▶ s3.lab.internal (VIP) ──▶ nginx/L4 ──▶ silo-{a1..a4}:9000
                                                  └── health check: /minio/health/live
```

| Option | Trade-off |
|---|---|
| TLS terminated at nginx (config in `../config/nginx-silo.conf`) | simple cert management, one place for HSTS; proxy must be redundant |
| TLS on each MinIO node + DNS round-robin | no proxy to fail, but 4 certs and clients see node names |
| L4 load balancer | best throughput, no HTTP awareness — health checks must still be HTTP |

This repo ships the nginx option because certificate renewal (ACME) and rate
limiting belong in one place; the backend still speaks TLS on 9000, so
`mc --insecure=false` works either way.

## Client access model

| Client | Credentials | Bucket access |
|---|---|---|
| pgBackRest (PostgreSQL backups) | long-lived key, `rw` on `pg-backups` | write + list own objects |
| Loki / Mimir | keys with `rw` on `logs-*` | write-heavy, delete blocked |
| Velero | STS via k8s service account | `rw` on `velero` |
| k8s CSI (if used) | STS | per-PVC prefix |
| admins | root or an `admin` IAM user, over the mgmt VLAN | full, from jump host only |

No application gets a key that can delete another application's bucket; bucket
policies in `config/policies/` are the templates.

## Sizing check (do this before adding nodes)

| Question | Answer for this design |
|---|---|
| How much usable capacity? | 128 TB per site; ~102 TB of objects at 80% |
| What does one node loss cost? | 25% of drives; writes continue (6/8 per set), no capacity loss for existing objects |
| What does one site loss cost? | reads/writes continue at the other site; RPO = replication lag |
| How long does a full heal take? | ~16 TB read per restored drive at the network/disk limit; budget hours, throttle with `mc admin heal --max-io` if clients suffer |
| How much does replication need? | 2 TB/day of change ≈ 0.7 Gbps sustained if spread evenly; schedule over the tunnel with headroom for management |

## Expansion without a redesign

| Need | Action | Caveat |
|---|---|---|
| more capacity, same fault tolerance | add 4 drives to each node (new pool of 16 drives, sets of 8) | new objects land in the new pool; old sets are unchanged |
| more capacity, fewer nodes | add nodes as a **new pool** (4 nodes minimum for a pool) | you cannot merge pools |
| higher durability | rebuild with EC:6+4 or more drives per set | requires a new silo, not an in-place change of set size |
| second site | same layout, then `mc admin replicate add` | see `03-replication.md` |

The next section is the interesting one: how two independent silos become one
namespace without becoming one failure domain.
