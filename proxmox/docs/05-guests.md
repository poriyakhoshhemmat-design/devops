# 05 — Guest design: VMs, containers and the knobs that matter

Choosing KVM vs LXC is the first decision; every other choice below assumes you
picked one and want it to perform and migrate correctly.

## VM or container?

| Criterion | KVM (`qm`) | LXC (`pct`) |
|---|---|---|
| Needs its own kernel / kernel modules | yes | no |
| Windows guests | yes | — |
| Running Docker inside | fine (nested) | possible with `features: nesting=1`, fragile |
| Density on one node | 10–40 typical | 30–100 typical |
| Startup | tens of seconds | seconds |
| Live migration | yes with shared storage | restart-style (`--restart`), not memory-stateful in practice |
| Snapshots | fast on RBD/qcow2/ZFS/thin | fast (rootfs subvolume/zvol) |
| Backups | `vzdump` with dirty-bitmap incremental | `vzdump` (no dirty bitmap; PBS still dedupes) |
| Security boundary | hardware-virtualised | shared kernel — a kernel bug is a host escape |

Rule of thumb: **databases, Kubernetes nodes, anything with a kernel module, and
anything you would not give root on the host → KVM.** Small single-purpose
services and the dense homelab tier → LXC.

## VM hardware model

```
machine: q35            modern chipset, PCIe, better for passthrough
bios: ovmf              UEFI; needs an EFI disk; required for Secure Boot
scsi1: local-zfs:vm-100-disk-0, iothread=1, discard=on, ssd=1
net0: virtio=..., bridge=vmbr0, tag=50, firewall=1, mtu=1
cpu: x86-64-v2-AES (custom, migration-safe) or host
memory: 8192, balloon=0 for databases
agent: enabled=1        qemu-guest-agent: IPs, FS freeze for backups, fstrim
```

### CPU type: the migration trap

| `cpu` | Behaviour |
|---|---|
| `host` | fastest, exposes every host flag — a VM live-migrating to a host with a different CPU generation may crash or refuse to migrate |
| `x86-64-v2-AES` / `kvm64` | portable, slightly slower, live migration across mixed hardware works |
| `custom` (named) | explicit flag set — the right answer for heterogeneous clusters |

In a cluster with identical nodes, `host` is fine. In a mixed cluster (or one you
will refresh node by node), use a named custom model and change it deliberately,
with the VM shut down.

### Memory: ballooning is not free

| Setting | Effect |
|---|---|
| `balloon=0` | fixed allocation; correct for databases, Ceph OSDs, latency-sensitive services |
| `balloon=<max>` | host can reclaim; good for stateless/dev workloads, terrible for anything that caches |
| `shares` | relative weight under contention (cgroup v2 `memory.low`-like) |
| KSM (`ksmtuned`) | dedupes identical pages; useful for many similar guests, costs CPU |

Overcommit is a ratio, not a guarantee: `RAM_all_guests × 1.2 ≤ RAM_host` is a
reasonable ceiling for ballooned guests, `× 1.0` if most are databases.

### Disk controllers and cache

| Choice | When |
|---|---|
| `virtio-scsi-single` + `iothread=1` | default for performance; one iothread per disk keeps I/O off the main loop |
| `virtio-blk` (`virtio0`) | simple, low overhead, fewer features (no discard on some versions) |
| `scsi` (emulated) | only for guests without virtio drivers |
| `ide`/`sata` | install-time fallback only |
| `cache=none` | default on RBD/ZFS: O_DIRECT into the guest's cache — safe and fast |
| `cache=writeback` | only with a battery-backed/enterprise array; risks data loss on host crash otherwise |
| `cache=unsafe` | never in production (host crash = lost writes acknowledged to the guest) |
| `discard=on` | required for guest TRIM → thin/ZFS/RBD reclaim; without it disks grow forever |
| `ssd=1` | tells the guest the disk is not rotational (changes `rotational` and elevator behaviour) |

### Snapshots, thin provisioning and disk space

- Thin storages (`LVM-thin`, ZFS zvols, RBD, qcow2) grow on write; `discard` +
  guest `fstrim` is what keeps them small.
- A snapshot on a thin storage pins every changed block: a 100 GiB disk with 20%
  churn per snapshot costs ~20 GiB per retained snapshot.
- `raw` on a **thick** LVM volume cannot be snapshotted — plan for `lvmthin` or
  `zfspool` if snapshots are part of the workflow.

## Cloud-init and templates

```
# one-time
qm create 9000 --name debian-12-template --memory 2048 --net0 virtio,bridge=vmbr0
qm importdisk 9000 debian-12-genericcloud-amd64.qcow2 local-zfs
qm set 9000 --scsi0 local-zfs:vm-9000-disk-0 --ide2 local:iso/cloud-init.iso --boot order=scsi0
qm set 9000 --serial0 socket --vga serial0 --agent enabled=1
qm template 9000
```

Per clone:

```bash
qm clone 9000 101 --name app-01 --full
qm set 101 --ciuser ops --sshkeys /root/.ssh/authorized_keys \
            --ipconfig0 ip=10.40.50.11/24,gw=10.40.50.1 \
            --nameserver 10.40.10.53
qm start 101
```

| Detail | Why it matters |
|---|---|
| `--ciuser` + `--sshkeys` | no passwords in cloud-init; keys only |
| `--ipconfig0` static | DHCP in a cluster means the inventory drifts (see `09`) |
| `serial0` | `qm terminal` gives a console without the graphical stack |
| linked clone (`--full` omitted) | instant, but the parent template cannot be deleted and space grows with divergence |
| snippets storage | cloud-init user-data files must live on a `snippets`-enabled storage |

## Containers (LXC) specifics

| Setting | Effect and caution |
|---|---|
| `unprivileged=1` | UID/GID mapped through `subuid`/`subgid`; the sane default. Cannot mount most host resources |
| `features: nesting=1` | required for Docker/systemd-in-container; weakens isolation |
| `features: fuse=1`, `keyctl=1` | needed by some apps (rclone, Kubernetes tooling) |
| `mp0: /tank/data,mp=/data` | bind mount — the container sees host data; a compromised container owns those files |
| `cores`, `memory`, `swap`, `cpulimit` | cgroup v2 limits; `swap` must be set for the container's OOM behaviour to be predictable |
| snapshots | `zfspool`/`lvmthin`/`dir` support them; a `dir` storage snapshot copies files (slow) |
| `pct enter 100` | root shell *inside*; whitelist who may do this (it is a `/vms/{vmid}` privilege) |

Anti-patterns worth naming: Docker inside LXC in production; a database in an
unprivileged container with `nesting=1` and a bind-mounted data dir; a container
holding the only copy of anything.

## Migration compatibility checklist

```bash
# same CPU model offered on both nodes?
qm showcmd 100 | tr ' ' '\n' | grep -i -- '-cpu'
# live migration needs shared storage and matching CPU flags
qm migrate 100 pve2 --online --with-local-disks
```

| Symptom | Cause |
|---|---|
| migration refuses: "host does not support…" | `cpu: host` on different CPU generations |
| migration hangs at 90% | RAM dirtying faster than the link (busy DB); set a migration network, or `--online` with downtime limit raised |
| guest runs but very slow after migration | ballooned memory + different NUMA topology; check `numa` and pinning |
| disk missing after migration | storage marked `shared 1` but is local (see `00-concepts.md §5`) |

## Per-guest performance checklist

- [ ] virtio for net and disk, `iothread=1` on the busiest disks
- [ ] `discard=on` and guest `fstrim.timer` enabled
- [ ] `agent=1`, qemu-guest-agent installed (IP reporting, FS freeze, TRIM)
- [ ] balloon off for databases and anything caching
- [ ] CPU model chosen for the cluster, not the node
- [ ] `cache=none` unless the storage has a battery
- [ ] backups assigned (PBS job), not just snapshots
