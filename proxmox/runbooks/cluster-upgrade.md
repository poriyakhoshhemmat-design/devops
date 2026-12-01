# Runbook — cluster and node upgrade

**Scope:** upgrading Proxmox VE (minor or major), its kernel, and the Ceph release
that ships with it. One node at a time, guests moved off, verified in between.

## 0. Preconditions

```bash
pveversion -v > /tmp/pveversion.before        # keep this
pvecm status; ceph -s; pvesm status; ha-manager status
qm list; pct list
# every guest must have a backup newer than the change window
proxmox-backup-client snapshots vm/100 | tail -3
```

Do not start if: quorum is unstable, Ceph is degraded, a backup job is running, or
you cannot reach the console (CRAC/IMM) of the node you are about to reboot.

## 1. Major-version check (PVE 8 → 9, or 7 → 8)

```bash
pve8to9 --full        # the release-specific checker; read ALL output
```

It flags removed storage plugins, deprecated guest options, Ceph releases that must
be upgraded first, and packages that will not survive. Fix those **before** the
first node, not during.

## 2. Evacuate one node

```bash
ceph osd set noout                      # if Ceph is in play
qm migrate <id> <other-node> --online    # or let HA relocate
pct migrate <ctid> <other-node>
qm list | grep <node-name>               # must be empty of guests
```

`noout` matters: without it, the reboot triggers a full rebalance of 1/3 of the
data and the cluster spends hours healing a 5-minute absence.

## 3. Upgrade the node

```bash
apt update
apt dist-upgrade -y            # NOT apt upgrade: kernels and Ceph need dist-upgrade
apt autoremove --purge -y      # old kernels, after a successful boot (see below)
reboot
```

For the Ceph release that requires a new major version: upgrade `ceph` packages on
all nodes **before** running `ceph osd require-osd-release`; PVE's docs per release
spell out the order. Never mix Ceph releases inside one window.

## 4. Verify before touching node 2

```bash
pveversion -v | head -3
pvecm status | grep -E 'Quorate|Nodes'
ceph -s | head -8                      # HEALTH_OK or at least no new warnings
pvesm status                           # every storage active
ha-manager status                      # nothing stuck in fence
qm migrate <id> <upgraded-node> --online   # prove migration works in the new direction
```

If any check fails, **stop**. A half-upgraded cluster is survivable; a
half-upgraded cluster with a second node rebooting is not.

## 5. Remaining nodes and cleanup

Repeat steps 2–4 for pve2, then pve3. Afterwards:

```bash
ceph osd unset noout
ceph -s                                # wait for HEALTH_OK
proxmox-boot-tool kernel list          # which kernels are installed/pinned
pveversion -v > /tmp/pveversion.after
diff /tmp/pveversion.before /tmp/pveversion.after   # the record of what changed
```

## 6. Rollback reality

There is no `downgrade` for a cluster. The practical options:

| Situation | Recovery |
|---|---|
| one node broken after upgrade, others fine | reinstall that node, `pvecm add`, restore guests from shared storage/PBS |
| quorum lost after upgrade | `quorum-loss.md`; do not force votes on two nodes |
| Ceph refuses to start after upgrade | the Ceph release order was wrong — restore the MON DB from the pre-upgrade snapshot **before** touching OSDs |

Which is why step 0 exists: the backup is the rollback.

## 7. Record

- `pveversion -v` before/after, per node, committed to the repo or wiki.
- Which guests were migrated where, and any that refused to migrate live.
- Duration per node (it becomes the estimate you quote next time).
- Anything `pve8to9` warned about that you deferred — with a date to fix it.
