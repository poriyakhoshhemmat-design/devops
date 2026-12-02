# 07 — Operations: upgrades, monitoring, capacity and housekeeping

Design decisions are cheap. This is the part that decides whether the platform
survives year two.

## Versioning and upgrade path

| Component | Pinned by | Checked with |
|---|---|---|
| Proxmox VE | Debian release (PVE 8 → Debian 12 bookworm) | `pveversion -v` |
| Kernel | `proxmox-kernel-*` packages | `uname -r`, `proxmox-boot-tool kernel list` |
| Ceph | the `ceph` release shipped with the PVE version (Quincy/Reef) | `ceph versions` |
| PBS | its own release stream, independent of PVE | `proxmox-backup-manager versions` |

Rules:

1. **One node at a time, guests moved off first.** Two nodes upgrading at once can
   lose quorum if either reboot hangs.
2. **Never change two layers in one window** (PVE *and* Ceph, PVE *and* network).
   If it breaks, you will not know which.
3. **Snapshot is not a rollback for the host.** Before a major upgrade, verify
   that guests are backed up and that the *other* nodes can host them.
4. **Major version first through the checker**: `pve8to9` (or the equivalent) lists
   removed features, deprecated storage plugins and guest configs that will not
   migrate. Run it on every node and read the whole output.

Node upgrade procedure (also in `runbooks/cluster-upgrade.md`):

```bash
# 0. baseline
pveversion -v > /tmp/pveversion.before
pvecm status; ceph -s; pvesm status; ha-manager status

# 1. evacuate
ceph osd set noout                       # if Ceph is in play
qm migrate <vmid> <other-node> --online  # or let HA relocate
# containers: pct migrate 100 other-node

# 2. upgrade
apt update && apt dist-upgrade -y
# 3. reboot, then verify BEFORE touching the next node
reboot
pvecm status && ceph -s && pvesm status && ha-manager status
ceph osd unset noout
```

`/etc/pve` is a replicated DB: an interrupted upgrade leaves the node able to
rejoin, but only if corosync comes back. If a node does not rejoin, stop and read
`runbooks/quorum-loss.md` — do not start "fixing" the surviving nodes.

## Monitoring: what to collect and what to alert on

PVE's own `pvestatd` feeds the UI and RRD graphs — good for "what happened", not
for paging. For that, add one of:

| Option | Effort | What you get |
|---|---|---|
| External metric server (InfluxDB/Graphite, built into PVE) | low | node/guest/storage metrics, 60 s resolution |
| `pve-exporter` (Prometheus) | low | `/api2/json` scraped into Prometheus, joins the existing alerting stack |
| `node_exporter` on each node instead of PVE metrics | medium | deep host metrics, but no guest/storage objects |
| PBS own metrics endpoint | low | datastore usage, task history, verify results |

This monorepo already runs Prometheus in `observability/prometheus-stack/`; the natural
integration is `pve-exporter` plus `node_exporter`, with the PVE API token from
`docs/06-access-and-security.md` scoped to `PVEAuditor`.

Alert set that prevents the usual 03:00 calls:

| Alert | Expression sketch | Why |
|---|---|---|
| quorum lost | `pvecm status` not `Quorate: Yes` | everything else is downstream |
| corosync RTT / loss | `corosync-cfgtool -s` non-zero loss, RTT > 5 ms | early warning before quorum |
| Ceph not `HEALTH_OK` for > 15 min | `ceph health detail` | degrade is fine, stuck-degrade is not |
| Ceph capacity > 80% | `ceph df` | at 95% it is read-only |
| OSD down | `ceph osd tree` | recovery window |
| backup age > 26 h per guest | PBS `snapshots` / `vzdump` log | the silent one |
| PBS datastore > 75% | `proxmox-backup-manager datastore status` | GC/prune not keeping up |
| verify job failed | PBS task log | corruption before restore |
| certificate expiry < 14 d | ACME task log / openssl | browser warnings, API failures |
| SMART reallocated/pending sectors | `smartctl -H`, `-A` | disk dying, weeks ahead of failure |
| node memory available < 10% | node_exporter | ballooning pressure, OOM risk |
| HA resource in `fence` state | `ha-manager status` | restart blocked |

## Capacity: the three curves

| Curve | Watch | Act at |
|---|---|---|
| Ceph/`df` used % | pool and overall | 75% (plan), 85% (add/buy), 95% (read-only) |
| RAM overcommit | sum(guest max) / host RAM | 1.2× for ballooned guests; 1.0× if mostly DBs |
| Backup footprint | PBS datastore % | 75%, with prune+GC verified working |

Monthly, write down three numbers: guests per node, storage used per pool, newest
backup age per guest. Trends matter more than the absolute value — "growing 4% a
month" with no headroom is a known-date incident.

## Logging and evidence

- `journalctl -u pve-cluster -u corosync -u pveproxy -u pvedaemon` is the first
  command in most incidents.
- Enable persistent journal (`/var/log/journal`) — a reboot otherwise erases the
  reason it rebooted.
- Ship syslog to the log host (the `observability/prometheus-stack` Loki from this repo):
  `/etc/rsyslog.d/50-remote.conf` → `*.* @@log.lab.internal:1514`.
- Task history is queryable: `pvesh get /nodes/pve1/tasks --limit 50
  --output-format yaml`, and every task's log is at `/var/log/pve/tasks`.
- Keep `pveversion -v` output in git (or a wiki) before and after every upgrade
  window; it is the only reliable "what changed" record.

## Config backup (the part everyone forgets)

Guest backups do not contain the platform's own configuration:

| Path | Contains | Backup method |
|---|---|---|
| `/etc/pve/**` | guest configs, storage, firewall, HA, SDN, ACLs | `vzdump --mode files` or `tar` to PBS/dir |
| `/etc/network/interfaces` | bridges, bonds, VLANs | same |
| `/etc/ceph/ceph.conf`, `/etc/pve/priv/ceph*` | Ceph keys | same, encrypted at rest |
| `/etc/pve/priv/**` | cluster keys, ACME account keys, token secrets | **encrypted archive**, never a public repo |
| `/etc/proxmox-backup/**` on PBS | datastore config, encryption key id | same + offline key copy |

```bash
# weekly, from cron or a PVE backup job with content=files
tar --acls --xattrs --numeric-owner -czf /var/lib/vz/dump/pve-config-$(date +%F).tgz \
    /etc/pve /etc/network/interfaces /etc/ceph /etc/hosts /etc/resolv.conf
```

Restore drill: extract into `/tmp`, diff against the live files. A config backup
you never diffed is a tarball, not a recovery plan.

## Housekeeping that extends life

| Task | Command | Frequency |
|---|---|---|
| purge old kernels | `proxmox-boot-tool kernel list`, `apt autoremove --purge` | after each upgrade |
| audit snapshots | `qm listsnapshot <vmid>`, `pvesm list` | monthly — snapshots pin disk space |
| scrub ZFS / Ceph deep-scrub | automatic, verify it ran | monthly |
| SMART long test | `smartctl -t long /dev/nvme0`, `-a` next day | quarterly per disk |
| rotate secrets | API tokens with expiry, ACME account keys | on expiry / offboarding |
| review ACLs | `pveum acl list`, `pveum user token list` | quarterly |
| growth review | the three curves above | monthly |

## On-call quick reference

```bash
# is the platform healthy?
pvecm status; ceph -s; pvesm status; ha-manager status
# what is that guest doing?
qm status <vmid>; qm config <vmid>; qm monitor <vmid> <<< 'info status'
# is a node alive but unhealthy?
systemctl --failed; journalctl -p err -b --no-pager | tail -50
# what did the last backup do?
pvesh get /nodes/<node>/tasks --typefilter vzdump --limit 10
# where is the space?
ceph df; zpool list; pvesm status; df -h
```

If the answer is "the UI is broken but guests are fine", the problem is
`pve-cluster`/`corosync`, not the guests — resist restarting anything until
`pvecm status` and `corosync-cfgtool -n` have been read.
