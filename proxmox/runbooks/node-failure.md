# Runbook — node failure (a PVE node is down)

**Scope:** one node of a 3-node cluster is unreachable — hardware, kernel panic,
power, or network. Guests on it are lost until it returns or HA restarts them.

## 0. Decide first: is the node dead, or is the network lying?

```bash
ping -c3 <node-ip>            # from two other nodes
ipmitool -I lanplus -H <bmc> -U admin chassis power status
ssh -o ConnectTimeout=5 root@<node> 'uptime'    # if it answers, it is not dead
```

| Evidence | Conclusion |
|---|---|
| no ICMP, BMC says power on, no SSH | node is up but wedged (kernel/hung) → treating as dead is correct |
| no ICMP, BMC says power off | dead: power/crash → HA should fence and restart |
| ICMP works, `pvecm status` fails | **cluster/network problem, not node failure** → `quorum-loss.md` |
| one of the other nodes also vanished | network partition — stop and read `quorum-loss.md` before anything |

Do not reboot the "healthy" nodes to "make it come back". That is how one node
becomes an outage.

## 1. Confirm quorum is intact

```bash
pvecm status | grep -E 'Quorate|Expected|Total votes'
# 2 of 3 votes = quorate = guests elsewhere can keep running and be restarted
ceph -s    # if Ceph is in play: 1/3 OSDs down, PGs degraded, still writable
```

## 2. Let HA do its job (if the guest is HA-managed)

```bash
ha-manager status
```

Expected sequence: `waiting` → `fence` → `recovery` → `started`.

| State | Meaning | Action |
|---|---|---|
| `fence` | CRM is waiting for the dead node's watchdog to fire | give it 2–3 min; if it never leaves `fence`, the watchdog is not working (see `docs/01-cluster-design.md#ha`) |
| `recovery` | restarting on another node | watch `qm status <id>` and the console |
| `started` | done, on a different node | verify the guest's disks are the shared/replicated ones |

If the guest is **not** HA-managed, nothing restarts it. That is the design; start
it manually once you know the storage is safe:

```bash
qm migrate <id> <surviving-node>   # only if the disk is shared and the old node is confirmed dead
qm start <id>
```

**Never start a guest whose disk is local to the dead node.** Two writers, one
volume, one corrupted filesystem.

## 3. Reduce risk while the node is absent

```bash
# Ceph: stop rebalancing a cluster that is already degraded
ceph osd set noout     # only if you do NOT expect the node back within minutes
# Disk pressure check on survivors
df -h /var/lib/vz; ceph df; pvesm status
```

With 3 nodes and `size=3`, losing one leaves `min_size=2` satisfied: I/O continues.
Losing a **second** node stops writes. Treat any second anomaly as a P1.

## 4. Recover the node

| Situation | Procedure |
|---|---|
| it boots, rejoins `pvecm status` | nothing else to do: check `ceph -s`, `pvesm status`, migration balance |
| boots but not in cluster | `pvecm updatecerts`, check corosync, `journalctl -u corosync` — usually ring/NIC or clock |
| cannot boot (disk) | reinstall the node, then `pvecm add <reachable-node>`; guests come from Ceph/PBS |
| never coming back | `pvecm delnode <name>`, `ceph osd crush remove` for its OSDs, rebuild storage |

After recovery:

```bash
ceph osd unset noout        # if you set it
ceph -s                      # back to HEALTH_OK? wait for it, don't rush
ha-manager status            # services back where the group allows
qm migrate <id> <node>       # optional: move guests home if you use no-failback=0
```

## 5. Write it down

- Time detected, time fenced, time guest back, data loss (seconds of writes lost).
- Whether the watchdog fired — if it did not, fix it before the next failure.
- Whether any guest was **not** HA-managed and why.
- The measured recovery duration is the number you quote next time, not the plan.
