# 00 — Concepts: what Proxmox VE actually is

Read this once and the rest of the documentation stops being a list of commands.

## 1. A hypervisor, two kinds of guest

Proxmox VE runs two virtualisation technologies side by side:

| | **KVM / QEMU** (`qm`) | **LXC** (`pct`) |
|---|---|---|
| What it is | full hardware virtualisation | OS-level containers sharing the host kernel |
| Guest kernel | its own | the host's |
| Typical boot | 20–60 s | 1–3 s |
| Memory | fixed or ballooned, own memory map | cgroup-limited, shared page cache |
| Best for | anything stateful, nested virtualisation, Windows, custom kernels, PCI passthrough | small services, DNS/DHCP/proxies, homelab pets, bulk-dense workloads |
| Weakness | heavier, needs virtio drivers for speed | kernel-version coupling, no kernel modules, some apps misbehave under cgroup v2, Docker-in-LXC needs nesting |
| Snapshots | storage-dependent, fast on RBD/qcow2/thin | very fast (rootfs is a subvolume/zvol), same constraints |
| Migration | live with shared storage; RAM-copy otherwise | live (CRIU) only via `pct migrate` with `--restart`, effectively a cold move for most workloads |

You can mix them freely on one node; the choice is per workload, not per host.
The mistake to avoid is running a database in an LXC container and then wondering
why its page cache and the host's are fighting.

## 2. The daemons that make up a node

```
systemd
├── pve-cluster        → mounts /etc/pve via pmxcfs (FUSE), joins the cluster
├── corosync           → membership + votes (port 5405/udp, 5406 for ring1)
├── pveproxy           → HTTPS API + web UI on :8006 (auth, CSRF, rate limit)
├── pvedaemon          → privileged task API (start/stop/migrate, cluster ops)
├── pvestatd           → every 10 s: node/guest/storage status → /etc/pve/.vmlist
├── pve-firewall       → generates nftables rules from the cluster/host/VM policy
├── pve-ha-crm         → one leader: HA decisions (fence, recover, migrate)
├── pve-ha-lrm         → per node: executes the CRM's decisions
├── pvescheduler       → cron-like: backup jobs, replication, PBS sync scheduling
├── spiceproxy         → console proxy (SPICE + noVNC via pveproxy)
└── qmeventd           → guest shutdown/crash notification
```

| Daemon down | What you observe |
|---|---|
| `pve-cluster` | `/etc/pve` empty or read-only, no VM configs, UI shows "cluster not ready" |
| `corosync` | node leaves the quorum; if it was one of three, the other two carry on |
| `pveproxy` | UI/API unreachable on that node, guests keep running |
| `pvestatd` | gauges freeze in the UI; historical graphs stop, guests unaffected |
| `pve-ha-crm` | HA stops reacting: guests stay where they are, no failover |
| `pve-firewall` | ruleset stays as last generated (fail-safe), not "everything open" |

This table is the fastest way to triage "the UI is broken": check
`systemctl status pve-cluster corosync pveproxy pvedaemon` before anything else.

## 3. `/etc/pve` is a replicated database

`pmxcfs` mounts a FUSE filesystem at `/etc/pve`, backed by a SQLite database
replicated over corosync:

- contains **configuration only**: guest configs, HA state, storage.cfg, firewall
  rules, SDN, PBS remotes, user/ACL data, cluster certificates
- every write is synchronous and needs a quorum round trip
- size-limited (roughly 30 nodes; a documented inode/size budget) — never store
  ISOs, backups or logs there
- `/etc/pve/local` is a symlink to `/etc/pve/nodes/<hostname>` — that is why the
  same path is valid on every node
- it is **not** backed up by distance; `vzdump` backs up guests, and the file
  backup job (`vzdump /etc/pve` with `--mode files`) is what protects this config
  store (see `docs/07-operations.md`)

```bash
pmxcfs -l                  # mount status
cat /etc/pve/.members      # membership as pmxcfs sees it
ls /etc/pve/nodes/         # one directory per node
cat /etc/pve/.rrd          # not a file: RRD data lives in /var/lib/rrdcached
```

## 4. Cluster = quorum + shared config, nothing more

The cluster gives you three things and no more:

1. one web UI/API for all nodes,
2. one copy of the configuration (`/etc/pve`),
3. the ability to move guests between nodes.

It does **not** give you:

| Not automatic | You need |
|---|---|
| guest restart on another node | HA enabled per guest + shared/replicated storage + fencing watchdog |
| shared storage | Ceph, NAS, or ZFS replication |
| backups | PBS or `vzdump` targets |
| load balancing | manual placement, HA groups, or an orchestrator above PVE |

Quorum is a majority vote: 3 nodes tolerate 1 failure, 2 nodes tolerate 0,
4 nodes still tolerate 1. Full detail in `01-cluster-design.md`.

## 5. Storage abstraction: `pvesm` and content types

`/etc/pve/storage.cfg` declares storages; each declares which **content types**
it may hold:

| Content | Meaning | Typical storage |
|---|---|---|
| `images` | VM disks (qcow2/raw/RBD/zvol) | `rbd`, `zfspool`, `dir`, `lvmthin` |
| `rootdir` | container root filesystems | `zfspool`, `lvmthin`, `dir`, `nfs` |
| `iso` | install media | `dir`, `nfs` |
| `vztmpl` | container templates | `dir`, `nfs` |
| `backup` | `vzdump` output | `dir`, `nfs`, `pbs` |
| `snippets` | cloud-init, hooks | `dir`, `nfs` |

```bash
pvesm status                 # every storage, type, shared?, active?, capacity
pvesm list local-zfs          # volumes on a storage
pvesm alloc local-zfs 100 vm-100-disk-1 32G
```

`shared` in `storage.cfg` is not cosmetic: it tells PVE whether live migration
can rely on the volume being visible from the target node. Claiming `shared 1` on
a local ZFS pool is how you get a VM that starts with an empty disk on the other
node.

Storage itself is covered properly in [`../storage/`](../storage).

## 6. Network abstraction: bridges and taps

PVE does not invent networking; it drives Linux bridges.

- a **bridge** (`vmbr0`) is the L2 switch inside the host,
- a **tap device** per guest NIC is plugged into that bridge,
- a **bond** aggregates physical NICs for the bridge,
- a **VLAN-aware bridge** lets one bridge carry many VLANs, with the guest NIC's
  `tag=` choosing its VLAN (untagged guests use `bridge-access`).

The whole guest data path is therefore:

```
guest virtio-net → tap100i0 → vmbr0 (VLAN tag) → bond0 (LACP) → ToR switch → L3
```

Every performance and connectivity problem in a guest is somewhere on that line,
and `docs/02-network-design.md` walks it.

## 7. Data protection: snapshot ≠ backup

| Mechanism | Lives on | Survives | Use for |
|---|---|---|---|
| `qm snapshot` (RBD/qcow2/ZFS/LVM-thin) | the same storage | accidental deletion, bad upgrade | minutes-to-hours rollback |
| `pvesr` (ZFS replication) | a second node's disk | node/hardware loss | warm standby, fast local failover |
| `vzdump` to PBS | separate machine | node loss, ransomware, operator error | the actual backup |
| PBS sync to a second site | third location | site loss | 3-2-1 |

Snapshots die with the storage they sit on. Replication copies corruption. Only
the PBS copy gives you a point-in-time you can restore *from* — and only if it has
been verified and restore-tested (`docs/04-backup.md`).

## 8. The API is the UI

Everything the web UI does is a REST call under `/api2/json`, authenticated by a
ticket or an API token. That matters for automation and for security:

```bash
pvesh get /nodes --output-format yaml
pvesh create /nodes/pve1/qemu/100/status/start
curl -H "Authorization: PVEAPIToken=automation@pve!ci=<uuid>" \
     https://pve1:8006/api2/json/nodes
```

Consequences:

- the UI cannot do more than the API; scoping an API token correctly is real
  security work, not an afterthought (`docs/06-access-and-security.md`),
- everything you script is reproducible; everything you click is not,
- task progress (`UPID`) and logs are queryable: `/nodes/{node}/tasks`.

## 9. What "production" changes

| Homelab habit | Production requirement |
|---|---|
| one node, local disks, no backup | 3 nodes, shared/replicated storage, PBS + offsite |
| root UI login with a password | realm users, groups, API tokens, 2FA, no root login |
| `latest` kernel, upgrades whenever | pinned kernels, one-node-at-a-time upgrades, tested rollback |
| snapshot before risky change | snapshot *and* verified backup off the box |
| "it's up, it's fine" | alerts on quorum, Ceph health, backup age, capacity |

## Glossary

| Term | Meaning here |
|---|---|
| **quorum** | majority of votes; without it `/etc/pve` is read-only |
| **pmxcfs** | the cluster filesystem behind `/etc/pve` |
| **knet** | corosync 3 transport (UDP/SCTP), supports two rings |
| **ring** | one corosync link; two rings = two independent paths |
| **QDevice** | external vote (`corosync-qnetd`) that breaks 2-node ties |
| **fencing** | forcing a failed node to stop before HA restarts its guests (watchdog) |
| **LRM/CRM** | local resource manager / cluster resource manager (HA) |
| **UPID** | task identifier returned by every async API call |
| **pvesr** | PVE storage replication, ZFS snapshots over SSH between nodes |
| **PBS** | Proxmox Backup Server: chunked, deduped, encrypted, verified backups |
| **dirty bitmap** | per-disk change tracking so PBS only ships changed blocks |
