# Runbook — quorum loss (the cluster is read-only)

**Scope:** `/etc/pve` is read-only or empty, the UI shows "cluster not ready", or
`pvecm status` says `Quorate: No`. Guests keep running; management does not.

**This is the runbook where impatience causes the most damage.** The goal is to
restore *voting*, not to force the filesystem writable.

## 1. Establish the facts on every node

```bash
for n in pve1 pve2 pve3; do
  echo "== $n"; ssh -o ConnectTimeout=4 root@$n \
    'pvecm status | grep -E "Quorate|Expected|Total votes|Flags"; corosync-quorumtool -s | head -6'
done
```

Write down which nodes are reachable and what each believes the expected vote
count is.

## 2. Classify

| Observation | Diagnosis | Go to |
|---|---|---|
| 2 of 3 nodes reachable and agreeing, 1 missing | normal 1-node loss | `node-failure.md` — do not touch quorum |
| all 3 reachable, no quorum, different views | network partition (corosync) | step 3 |
| 1 node reachable, "expected votes 1" | the survivor is a lonely minority | step 4 |
| all nodes down/rebooting after power loss | cold start, no votes yet | step 5 |

## 3. Partition: fix the links, not the votes

```bash
corosync-cfgtool -n            # which ring is up?
ip -br a; cat /proc/net/bonding/bond0
journalctl -u corosync -n 100 | grep -E 'link|error|TOTEM'
```

| Finding | Fix |
|---|---|
| ring0 up, ring1 down, quorum fine | one switch/NIC — fix at leisure, quorum is not at risk |
| both rings down on one node | NIC/bond/VLAN change — revert it |
| all nodes see different membership | check VLAN tagging, MTU, duplicate IPs, storm control on the ToR |
| corosync restarted in a loop | `token`/`consensus` mismatch in `corosync.conf` after a partial edit |

Only after the links are healthy: `systemctl restart corosync` **one node at a
time**, never two, and confirm quorum returns between each.

## 4. Single survivor: do NOT "fix" it into a new cluster

A lone node with `Total votes 1, Quorate 1` needs the others back, or it needs an
arbiter. Options, in order of preference:

1. **Bring the others back** (power, network, disk). This is almost always right.
2. **Add the QDevice** if the site is permanently 2 nodes: `pvecm qdevice setup <arbiter>`
   gives the survivor a tie-break vote, and it becomes quorate again.
3. **Force expected votes — last resort, one node, and only if the others are gone
   for good:**

```bash
pvecm expected 1        # tells this node to consider 1 vote sufficient
```

This is a **data decision**: if a partition is not real and the other nodes are
alive, they will diverge and you will have two clusters with the same guests.
Never do this on more than one node, and never while another node is reachable.

## 5. Cold start after a full power loss

```bash
# on the node with the lowest nodeid (or any, if unsure)
systemctl start pve-cluster corosync
pvecm status
```

If all three come up, quorum forms on its own (2/3 votes). If one node's
`corosync.conf` is stale, `pvecm add` it again rather than editing files by hand.

## 6. After quorum is back

```bash
pvecm status                      # Quorate: Yes, expected votes correct
pvecm nodes                       # all members visible
pmxcfs -l                         # filesystem rw
ha-manager status                 # services settled, none stuck in 'fence'
ceph -s                           # if Ceph is in play: HEALTH_OK eventually
```

Then reconcile reality: a guest that was started manually on a survivor while
another node still thought it owned it must be checked for split-brain
(`qm status`, filesystem consistency, `fsck`/DB check if it ever ran twice).

## 7. The two questions in the postmortem

1. Why did quorum go away — a node, a switch, a VLAN change, or a stretched link
   that should never have been part of the cluster?
2. Would a QDevice have turned this into a non-event? If yes, install it.
