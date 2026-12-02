# 08 — Troubleshooting: symptom → layer → command

Proxmox failures are almost always in one of five layers. Work outward from the
bottom, never from the guest UI upwards.

```
1 hardware / kernel     dmesg, smartctl, ipmitool
2 pve daemons           pve-cluster, pveproxy, pvedaemon, pvestatd
3 cluster               corosync, quorum, pmxcfs
4 storage               ceph / zfs / nfs reachability + latency
5 network + guest       bridge, tap, VLAN, firewall, guest OS
```

A useful habit: run `pvecm status && ceph -s` **before** touching anything. Half
of "the cluster is down" tickets are a single node with a broken corosync link,
and half of those become real outages because someone rebooted the healthy nodes
too.

## Guests

| Symptom | First checks | Usual cause |
|---|---|---|
| `VM is locked (backup)` | `qm config <id>` → `lock:`, `qm unlock <id>` only after the task really died (`pvesh get /nodes/<n>/tasks`) | interrupted vzdump/migration/snapshot |
| won't start: `volume does not exist` | `pvesm list <storage>`, `qm config` disk lines | storage not mounted, or disk allocated on a storage that is inactive |
| won't start: `kvm: ... failed` | `journalctl -u pvedaemon -n 50`, `dmesg` | KVM module missing (nested virt in a VM), memory overcommit, bad CPU type |
| starts, then dies in seconds | console: `qm terminal <id>`; `qm monitor <id>` → `info status` | bootloader/disk order, cloud-init disk missing, UEFI without EFI vars |
| boots but no network | `qm config` (bridge/tag), `bridge link`, `tcpdump -i vmbr0 -nn vlan` | VLAN not in `bridge-vids`, firewall blocking, wrong gateway in cloud-init |
| very slow disk | `ceph osd perf`, `zpool iostat 1`, `iostat -x 1`, `qm config` cache/iothread | `cache=writeback` on non-BBU storage, missing iothread, degraded pool |
| CPU "steal" high | `qm config` cpu type, host `top`/`mpstat`, cgroup limits | host contention, ballooning, CPU model mismatch after migration |
| clock drift | `chronyc tracking` in guest + host | guest using host time without NTP; Ceph/auth symptoms follow |
| guest filesystem full | `qm guest exec`/console, `df -h` | snapshots pinning space, no `discard`, logs |

## Cluster and quorum

| Symptom | Checks | Cause / action |
|---|---|---|
| UI shows "cluster not ready" on one node | `pvecm status`, `corosync-cfgtool -n`, `journalctl -u corosync -n 100` | ring down (NIC/switch/VLAN), knet crypto mismatch after a partial upgrade |
| `/etc/pve` empty or read-only on one node | `pvecm status` (Quorate?), `pmxcfs -l` | node lost quorum; **do not** write, read `runbooks/quorum-loss.md` |
| whole cluster says "no quorum" | `corosync-quorumtool -s` on each node | two nodes down, or a network partition; expected votes may need attention |
| node rejoins but certificates fail (401/595) | `pvecm updatecerts --force`, `pvecm nodes` | hostname/IP changed, or clock skew > 5 min |
| cannot remove a dead node | `pvecm delnode <name>` | refuses if it is the last vote — see the runbook (`pvecm expected 1` is a last resort) |
| HA guest stuck in `fence` | `ha-manager status --verbose`, `cat /sys/class/watchdog/*/state` | no working watchdog → HA will not start the guest elsewhere |

## Storage

| Symptom | Checks | Cause |
|---|---|---|
| `pvesm status` shows storage `inactive` | `mount`/`showmount` (NFS), `systemctl status ceph-mon@*`, `zpool list` | upstream down; PVE will not fail over silently |
| NFS stale handle after NAS failover | `dmesg` (`NFS: server not responding`) | need `hard` mounts + remount; multipath/HA NAS required for production |
| Ceph `slow ops` | `ceph osd perf`, `ceph daemon osd.N perf dump`, `ceph -s` | disk latency, cluster-network saturation, MTU mismatch |
| Ceph `pgs degraded` after node loss | `ceph -s`, `ceph osd tree` | normal recovery; throttle it (`docs/../storage/docs/ceph.md`) instead of "helping" |
| pool or `zpool` near full | `ceph df`, `zpool list -o name,capacity` | snapshots, no discard, failed GC — act at 80%, not 95% |
| restore/backup far slower than expected | `iostat -x 1` on PBS, `proxmox-backup-manager datastore status` | HDD-backed datastore single-stream; 1 GbE cap |

## Network

| Symptom | Checks | Cause |
|---|---|---|
| bond shows one slave down | `cat /proc/net/bonding/bond0`, `ethtool -S <nic>` | cable/SFP/LACP negotiation; `lacp-rate fast` should recover in ~1 s |
| jumbo frames work node→node but not node→NAS | `ping -M do -s 8972` to each target | MTU mismatch on one path; VLAN-aware bridge inheriting 1500 |
| guest cannot reach gateway | `bridge vlan show`, `ip -d link show vmbr0`, `tcpdump -i vmbr0 -e` | tag not allowed, firewall drop, duplicate MAC/IP |
| intermittent loss between nodes only | `corosync-cfgtool -s`, `ip -s link` (errors/drops) | saturated ring (backup job on the management VLAN), duplex mismatch |
| migration traffic crosses the transit link | `pvesh get /nodes/<n>/migrate` | `migration network` not set (`docs/02-network-design.md`) |
| everything slow after a switch change | `bridge link`, `journalctl -k | grep -i mtu` | MTU, spanning tree, or storm control |

## Interface and access

| Symptom | Checks | Cause |
|---|---|---|
| 500 from the API on one node | `systemctl status pve-cluster`, `journalctl -u pveproxy -n 50` | pmxcfs not mounted: quorum, or a corrupted DB |
| 401/ticket failures only from automation | `pveum user token list`, token expiry | expired token, `privsep` ACL missing |
| login loops back to the form | browser cookies, `journalctl -u pveproxy` | clock skew (tickets are time-bound), wrong cert/domain |
| 2FA prompts forever | TOTP clock drift on the phone | re-enrol or use the recovery key |
| cannot open console (SPICE/noVNC) | `systemctl status spiceproxy`, firewall 3128 | proxy blocked or node not in cluster view |

## Backups

| Symptom | Checks | Cause |
|---|---|---|
| job fails: `no space left` | `proxmox-backup-manager datastore status`, GC log | datastore full — prune/GC, then extend |
| job fails: `snapshot feature is not available` | `pvesm status` type | storage cannot snapshot → use `suspend`/`stop` mode |
| incremental as slow as full | task log, guest uptime | dirty bitmap invalidated by a guest reboot |
| verify fails on one snapshot | PBS task log, `smartctl` | bit rot; delete that snapshot and re-back up |
| sync job red | PBS sync task, tunnel `wg show` | link down or rate limit too aggressive |
| restore boots but app data looks old | snapshot timestamp chosen | human error — use the intended restore point |

## Time, space, and the two numbers to always know

```bash
timedatectl            # NTP synchronised? cluster tickets and Ceph need it
df -h /var/lib/vz      # node-local space (logs, ISO, dumps)
ceph df | tail -5      # pool capacity and MAX AVAIL
zpool list -o name,cap  # local ZFS headroom
```

A surprising number of "cluster is broken" incidents are: full `/var` on one
node, clock skew on one node, or a `noout` flag left set after a maintenance
window (the cluster spends days healing something that was already fine).

## Command appendix

```bash
# platform
pvecm status; pvecm nodes; pvecm expected 1 --force   # last only, see runbook
corosync-cfgtool -n; corosync-cfgtool -s; corosync-quorumtool -l
systemctl status pve-cluster corosync pveproxy pvedaemon pvestatd pve-firewall
pmxcfs -l; cat /etc/pve/.members
# guests
qm list; qm config 100; qm status 100; qm terminal 100; qm monitor 100
pct list; pct config 100; pct enter 100
# tasks and logs
pvesh get /nodes/pve1/tasks --limit 20 --output-format yaml
journalctl -u pvedaemon -n 100 --no-pager
# storage
pvesm status; pvesm list local-zfs
ceph -s; ceph osd tree; ceph osd df; ceph df; ceph health detail
zpool status -xv; zfs list -o space
# network
ip -br a; ip -d link show vmbr0; bridge vlan show; cat /proc/net/bonding/bond0
corosync-cfgtool -n; ping -M do -s 8972 -c2 <peer>
# HA
ha-manager status; ha-manager config; cat /sys/class/watchdog/*/state
```
