# 01 — Cluster design: quorum, pmxcfs, HA and failure behaviour

Proxmox VE is not "three servers with a shared web UI". A cluster is a
distributed filesystem (`pmxcfs`) kept coherent by a Raft-like quorum over
corosync, and every design decision below follows from that sentence.

## The three layers people confuse

| Layer | What it is | What happens when it breaks |
|---|---|---|
| **corosync / knet** | membership + vote transport, UDP/SCTP on port 5405 (and 5406 for a second ring) | nodes can't agree on membership → cluster loses quorum → `/etc/pve` goes read-only |
| **pmxcfs** | FUSE filesystem in `/etc/pve`, one SQLite database replicated to every node, writes are synchronous | high latency or packet loss makes *every* API call slow; it is a single write-consistency domain |
| **HA manager** | `ha-manager` / `pve-ha-lrm`, decides who runs what and restarts guests | no fencing → a "dead" VM runs twice → corruption |

Practical consequence: **corosync health is cluster health**. A saturated 1 GbE
management link shared with backups degrades the whole UI and every migration
long before it shows up as an outage.

## Node count and quorum

Votes are majority-wins. With `N` nodes, quorum is `floor(N/2)+1`:

| Nodes | Quorum needed | Survives | Verdict |
|---|---|---|---|
| 2 | 2 | 0 | **never** — losing either node freezes `/etc/pve` (read-only until quorum returns) |
| 3 | 2 | 1 node | standard production minimum |
| 4 | 3 | 1 node | no better than 3, more hardware, more corosync traffic |
| 5 | 3 | 2 nodes | for large clusters, not a homelab |
| 2 + QDevice | 2 of 3 votes | 1 node | correct way to run a small site |
| 4 + QDevice | 4 of 5 | 1 node | only if you must have even counts |

```bash
pvecm status                 # Quorate: Yes/No, expected votes, total votes
pvecm expected 1             # temporary, emergency only - see runbooks
corosync-quorumtool -s       # the same data without pmxcfs
```

### Why a QDevice instead of a 4th node

A QDevice is `corosync-qdevice` on each node plus `corosync-qnetd` on a third
location — a €5/month VPS is enough, because it only casts one tie-breaking vote
and never stores cluster data or runs guests.

```bash
# on the arbiter host (separate failure domain!)
apt install corosync-qnetd
# on every cluster node
apt install corosync-qdevice
pvecm qdevice setup 203.0.113.10       # arbiter IP, needs port 5403/tcp
pvecm status                            # "Flags: Quorate Qdevice-NR"
```

Do **not** put the arbiter in the same rack as the nodes: the failure you are
protecting against is "this site lost power/network".

## Corosync links

Corosync 3 uses **knet** (UDP by default, SCTP optionally) and supports two
independent links per node. Two rings on physically separate NICs and separate
switches mean a single switch failure or a bad SFP degrades to one ring instead
of losing the cluster.

```bash
corosync-cfgtool -n          # per-link status, node ids, addresses
corosync-cfgtool -s          # ring latency and packet loss
corosync-cpgtool             # cluster process groups
```

What to look for:

| Signal | Healthy | Act |
|---|---|---|
| `corosync-cfgtool -s` RTT | < 2 ms, ideally < 1 ms | > 5 ms or rising → investigate before it pages you |
| packet loss | 0.000% | any sustained loss → check NIC errors, LACP, spanning tree, MTU |
| `corosync-cfgtool -n` links | both `status: link_ok` | one link down → fix the SFP/switch, don't wait for the second |

**Latency budget** (measured RTT between nodes):

| RTT | Verdict |
|---|---|
| < 1 ms | ideal (same rack, direct L2) |
| 1–2 ms | acceptable |
| 2–5 ms | marginal: increases fsync latency of every `/etc/pve` write |
| > 5 ms | do not cluster; use two clusters + PBS sync + QDevice |

This is why a colo↔home "cluster" is the wrong design even when WireGuard works
perfectly for management: WireGuard adds 1–3 ms plus jitter, and corosync is the
one component that cannot absorb it. `docs/05-runbooks.md#cross-site` has the
recovery procedure for when someone tries anyway.

## pmxcfs in practice

- Every node holds a full replica of the cluster DB (guests' configs, HA state,
  firewall rules, SDN config, PBS remote definitions).
- Writes require a quorum round trip: `qm set`, API calls, and even `pct enter`
  bookkeeping all touch it.
- The filesystem is capped (about 30 nodes / limited inode budget). It holds
  **config, not data** — never store ISOs, backups or logs in `/etc/pve`.
- `/etc/pve/local/` is symlinked to `/etc/pve/nodes/<node>/`; editing a node's
  file from another node is allowed and is how you recover a broken node.

```bash
pmxcfs -l        # status only
pvecm updatecerts --force   # regenerate node certs after a hostname/IP change
cat /etc/pve/.members       # membership view, same data corosync uses
```

## HA: what actually restarts a guest

HA is opt-in per guest. A VM without `ha-manager` state runs on its node and
simply dies with it.

```bash
ha-manager status                       # quorum + lrm status + service states
ha-manager config                       # /etc/pve/ha/resources.cfg view
ha-manager set 100 --state started --group prod-1
```

The chain on node failure:

1. `pve-ha-crm` (one leader in the cluster) notices the node left the quorum.
2. It issues a **fence** request. Fencing is done by the node itself via a
   watchdog — `/dev/watchdog` from a hardware IPMI/BMC, or `softdog` as a fallback.
3. If the node does not fence itself, the service stays in `fence` state; the CRM
   will **not** start the guest elsewhere, because a surviving-but-partitioned node
   might still be writing to the same disk.
4. After fencing, the service is recovered on a node allowed by its group.

```bash
cat /sys/class/watchdog/*/state      # active watchdog devices
ha-manager status --verbose
```

Requirements for HA to be useful:

| Requirement | Why |
|---|---|
| shared or replicated storage | the guest must be startable on another node (Ceph RBD, or `pvesr` ZFS replication) |
| ≥ 3 nodes (or QDevice) | a surviving minority cannot start anything: no quorum, no CRM |
| working watchdog | without fencing, HA refuses to restart the guest anywhere |
| `max_restart` / `max_relocate` sane | prevents a crash-looping VM from migrating around the cluster forever |

## Live migration vs replication

| Storage layout | Migration type | Notes |
|---|---|---|
| Ceph RBD | live, `qm migrate` | memory + disk state stay put; only RAM is copied over the migration network |
| NFS/iSCSI SAN | live | same |
| Local ZFS + `pvesr` | live with `--with-local-disks` | copies RAM *and* the changed disk blocks over the migration network; the initial full copy is slow |
| Local ZFS, no replication | offline | VM stops, disk is copied, guest restarts: downtime = disk size / link speed |

`pvesr` keeps up to `zfspool:replicate` snapshots (default 15 minutes apart) and
is **not** a substitute for backups — it is a synchronised copy of corruption.

```bash
pvesr status                      # replication health per guest
pvesr run --id 100                # force a sync now
qm migrate 100 pve2 --with-local-disks --online
```

## Sizing the nodes

| Node role | CPU | RAM | Disk | Reasoning |
|---|---|---|---|---|
| PVE node (3 nodes) | 8–16 cores | 64–128 GiB | 2× NVMe boot (RAID1) + 3× NVMe OSD | RAM is driven by VM overcommit + Ceph OSD (4 GiB per OSD) |
| PBS | 4–8 cores | 16–32 GiB | 2× SSD (boot) + HDD pool | PBS dedupes, so RAM scales with chunk metadata; verify jobs are CPU |
| Arbiter (QDevice) | 1 vCPU | 512 MiB | 8 GiB | it only votes |

The Ceph rule of thumb that matters here: **plan 4 GiB RAM per OSD** plus VM
memory. Three nodes × 3 OSDs = 36 GiB of RAM that is not available to guests.

## Cluster lifecycle rules

- **Upgrade one node at a time**, never two, and migrate guests off first:
  `qm migrate` → `apt dist-upgrade` → reboot → verify `pvecm status` and
  `ceph -s` before touching the next.
- **`pvecm updatecerts`** after any node rename or IP change; corosync uses IPs,
  pmxcfs uses certificates, and mismatches produce confusing 401/595 errors.
- **Never** restore `/etc/pve` from a backup into a running cluster; the DB is
  replicated and a stale copy will be overwritten or corrupt peers.
- **Node removal** shuts the node out cleanly: move guests off, `pvecm delnode`,
  then wipe `/etc/pve/corosync.conf` on the removed node (`pvecm expected 1` dance
  in the runbooks if it refuses).
