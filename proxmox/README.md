# proxmox — the platform, explained

Proxmox VE is a Debian-based hypervisor with a cluster layer, a storage layer, a
network layer and a backup family bolted on top. Most outages come from treating
it as "VMware but free" instead of understanding those four layers separately.

This directory is written as a short book: concepts first, then the design, then
the configs, then the runbooks for the bad days.

## The mental model

```
      ┌─────────────────────────── management plane ───────────────────────────┐
      │  web UI :8006  ·  API (pveproxy/pvedaemon)  ·  pvesh  ·  RBAC/realms   │
      └───────────────┬──────────────────────────────────────┬─────────────────┘
                      │                                      │
   ┌──────────────────┴──────────────────┐   ┌───────────────┴────────────────┐
   │ compute plane                       │   │ cluster plane                   │
   │  qm (KVM/QEMU VMs)                  │   │  corosync  → membership, votes  │
   │  pct (LXC containers)               │   │  pmxcfs    → /etc/pve, replicated│
   │  cgroups, ballooning, iothreads     │   │  ha-manager→ restart + fencing  │
   └──────────────────┬──────────────────┘   └───────────────┬──────────────────┘
                      │                                      │
      ┌───────────────┴───────────────┐   ┌──────────────────┴────────────────┐
      │ storage plane                 │   │ network plane                     │
      │  pvesm · storage.cfg          │   │  vmbr* bridges · bonds · VLANs    │
      │  ZFS · Ceph RBD · NFS/iSCSI   │   │  SDN zones/vnets · PVE firewall   │
      │  pvesr (ZFS replication)      │   │  corosync rings · Ceph networks   │
      └───────────────┬───────────────┘   └───────────────────────────────────┘
                      │
      ┌───────────────┴───────────────────────────────────────────────────────┐
      │ data-protection plane                                                  │
      │  vzdump → Proxmox Backup Server (chunked, deduped, encrypted, verified) │
      │  snapshots (fast, same disk) · PBS sync (offsite) · tape (optional)     │
      └───────────────────────────────────────────────────────────────────────┘
```

Two rules follow from that picture and explain almost every design decision in
this directory:

1. **`/etc/pve` is a database, not a directory.** It lives on `pmxcfs`, is
   replicated to every node, and every write needs quorum. If corosync is
   unhealthy, everything — including the web UI — feels broken.
2. **A cluster is not HA, and HA is not a backup.** Three nodes without HA-flagged
   guests and shared storage just means three nodes that lose quorum together.

## Where to start

| You are… | Read |
|---|---|
| new to Proxmox and want the concepts | [`docs/00-concepts.md`](docs/00-concepts.md) — daemons, KVM vs LXC, pmxcfs, what each layer actually does |
| designing the cluster | [`docs/01-cluster-design.md`](docs/01-cluster-design.md) — quorum, corosync, HA, fencing, migration, failure behaviour |
| designing the network | [`docs/02-network-design.md`](docs/02-network-design.md) — VLANs, bonds, MTU, Ceph networks, corosync rings, firewall layers, colo↔home routing |
| choosing storage | [`storage/`](storage) — Ceph vs ZFS vs NAS, capacity math, pool/dataset design, storage runbooks |
| connecting two sites | [`wireguard/`](wireguard) — tunnel concepts, routed (never bridged) site link, admin peers, MTU/NAT debugging |
| planning backups | [`docs/04-backup.md`](docs/04-backup.md) — dedupe, dirty bitmaps, prune/GC/verify, retention math, restore paths |
| designing guests | [`docs/05-guests.md`](docs/05-guests.md) — VM vs container, CPU types, ballooning, disk controllers, cloud-init, templates |
| locking it down | [`docs/06-access-and-security.md`](docs/06-access-and-security.md) — realms, API tokens, pools, 2FA, ACME certs, firewall, hardening |
| running it day to day | [`docs/07-operations.md`](docs/07-operations.md) — upgrades, monitoring, capacity, backup verification policy |
| something is broken | [`docs/08-troubleshooting.md`](docs/08-troubleshooting.md) — symptom → layer → command |
| splitting colo and home | [`docs/09-colocation-and-selfhosting.md`](docs/09-colocation-and-selfhosting.md) — failure domains, what crosses the link, operations without stretching the cluster |
| it is 03:00 | [`runbooks/`](runbooks) — node loss, quorum loss, OSD replacement, PBS restore, upgrade, cross-site |

## The design at a glance

| Aspect | Decision | Documented in |
|---|---|---|
| Cluster | 3 nodes, dual corosync rings, QDevice when a site has fewer than 3 | `docs/01-cluster-design.md` |
| Guests | KVM for anything stateful or needing its own kernel; LXC for pets with a shared kernel | `docs/05-guests.md` |
| Storage | Ceph RBD for HA + live migration, ZFS mirrors for raw speed, NAS for capacity/archives | `storage/` |
| Network | Two bonds: VM traffic (1500) and storage/Ceph (9000); no routing on PVE itself | `docs/02-network-design.md` |
| Protection | PBS on its own machine, colo → home sync, restore tested quarterly | `docs/04-backup.md` |
| Access | Realm users + groups + API tokens with scoped privileges; no root login to the UI | `docs/06-access-and-security.md` |
| Sites | Two independent clusters joined by WireGuard + PBS sync — never stretched corosync | `docs/09-colocation-and-selfhosting.md` |

## Configs

| File | Purpose |
|---|---|
| `config/corosync.conf` | annotated 3-node dual-ring cluster config (generated by `pvecm`, edited rarely) |
| `config/network/interfaces` | bond0/bond1, VLAN-aware `vmbr0`, `vmbr1` with MTU 9000, corosync ring1 VLAN |
| `config/sdn/zones.cfg`, `config/sdn/vnets.cfg` | SDN zone + vnet definitions for tenant networks |
| `config/ceph/ceph.conf` | public/cluster networks, replicas, MTU notes |
| `config/ha/groups.cfg`, `config/ha/resources.cfg` | placement groups, restart/relocate limits, no-failback |
| `config/firewall/cluster.fw`, `config/firewall/host.fw` | datacenter IPSets + per-node rules |
| `config/pbs/datastore.cfg`, `prune.cfg`, `verify.cfg`, `sync.cfg` | datastores, retention, verification, offsite sync |
| [`wireguard/`](wireguard) | the site-to-site link: concepts, site-to-site + remote-access design, ops, configs, audit/status scripts, runbooks |
| `storage/config/*` | `/etc/pve/storage.cfg`, pool/dataset creation scripts, TrueNAS iSCSI settings |

## Scripts

```bash
make audit          # read-only health report: cluster, quorum, ceph, storages, backup age
make validate       # config sanity + shellcheck, no cluster needed
```

`scripts/cluster-audit.sh` prints one paste-able report: `pvecm status`,
`corosync-cfgtool -n/-s`, `ceph -s`, `pvesm status`, newest backup per guest.
Nothing in it changes state.

## Scope, and what this is not

- **Nodes, addresses and OSD device paths are placeholders** (`pve1..3`,
  `10.40.x.x`, `/dev/nvme0n1`). Names and IPs in the docs match the configs, so
  you can replace them mechanically.
- **No hardware or price sizing.** Capacity is expressed in raw → usable GiB with
  replication and parity factors, and in behaviour (IOPS vs throughput), because
  those are the numbers that decide the design.
- **Not executed against a real cluster here.** What does run: config parsing,
  `shellcheck`, and the scripts' dry-run paths (`make validate`). The runbooks
  mark every destructive command.
- **Version assumptions:** Proxmox VE 8.x (Debian 12), Ceph Quincy/Reef as shipped
  by PVE, PBS 3.x. Major-version differences are called out where they matter.
