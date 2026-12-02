# Runbook — drive failure or node loss

**Scope:** one drive offline, one node offline, or two nodes offline. The silo is
erasure coded; the difference between the three cases is whether writes continue.

## 0. Know which case you are in

```bash
mc admin info silo-a                     # drive states, node states, capacity
./scripts/silo-audit.sh                  # same, with thresholds and an exit code
mc admin heal silo-a --dry-run           # what would be rebuilt, and how much
```

| State | Writes | Action |
|---|---|---|
| 1 drive offline | yes | heal is automatic; verify it started |
| 1 node offline (4/16 drives) | **yes** (6/8 per set) | let it heal on return; do not touch other nodes |
| 2 nodes offline | **no** in the affected sets | bring one back first, then the other |
| capacity above 85% while degraded | yes, but healing needs space | free space before healing, or heal will stall |

EC:4+4 needs 5 of 8 drives per set for writes, 4 for reads. Losing one node takes
2 drives out of each set — comfortably inside the write quorum. Losing two nodes
takes 4, which is the write edge but still readable.

## 1. One drive

```bash
# confirm it is the drive and not the controller/cable
mc admin info silo-a | grep -i offline
journalctl -k | grep -iE 'ata|nvme|i/o error' | tail -20
smartctl -a /dev/sdX | head -20

# replace: format the new disk, mount at the same path, then heal
mkfs.xfs -f -L silo-replaced /dev/sdX
mount /srv/silo/3          # same mountpoint as the failed drive
mc admin heal silo-a --dry-run
mc admin heal silo-a -r --max-io 100     # throttle: clients keep their throughput
```

Heal reads from the surviving shards and rewrites the missing ones. It is I/O and
CPU heavy: throttle during business hours, and expect hours per 16 TB drive.

## 2. One node

```bash
# 1. do NOT restart the other nodes. Confirm the node is actually down:
mc admin info silo-a | grep -A2 <node>
ping -c3 <node-ip>

# 2. check that clients still work (they should: 6/8 per set)
mc cp /etc/hostname silo-a/pg-backups/.availability-test && mc rm silo-a/pg-backups/.availability-test

# 3. fix the node (power, disk, OS) and let it rejoin; heal starts on its own
mc admin info silo-a | grep -iE 'offline|healing'
mc admin heal silo-a --dry-run
```

If the node will be gone for days, that is acceptable: the silo runs degraded, but
you have **no further fault tolerance** in that site. Escalate: either restore the
node or accept and document the risk window.

## 3. Two nodes (write outage)

This is the emergency case: half the cluster is gone and some sets cannot reach
write quorum.

```bash
# 1. confirm it is two nodes, not an API/network problem on your side
mc admin info silo-a
ss -lntp | grep 9000

# 2. bring back the node with the *most* drives healthy, first
#    (one at a time, wait for `mc admin info` to show it online before the next)

# 3. as soon as one node is back, verify writes
mc cp /etc/hostname silo-a/pg-backups/.availability-test
```

Never "help" by restarting the remaining nodes: a rolling restart of a 4-node
cluster with 2 down turns a write outage into a data-reconstruction storm, and
application clients will see 503s for the duration.

## 4. After any recovery

```bash
mc admin heal silo-a --dry-run      # should report nothing left
./scripts/silo-audit.sh             # capacity, drives, replication, public buckets
mc admin replicate status silo-a    # healing consumed bandwidth: replication may lag
```

Healing and replication compete for the same network. Expect `Pending Size` to rise
during a heal and drain afterwards; if it keeps rising, throttle the heal
(`--max-io`) so replication wins.

## 5. What to write down

- Which drive/node, and the SMART evidence before wiping anything.
- Whether writes were ever refused (client logs) — that is the difference between
  a degraded period and an outage.
- Heal duration and the capacity at which it ran: healing a near-full silo is how
  you discover the 85% threshold the hard way.
- If a set went read-only: the exact time window, so applications can be checked
  for failed writes they silently retried.
