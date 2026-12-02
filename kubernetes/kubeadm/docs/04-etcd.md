# 04 — etcd: the cluster's only copy of itself

etcd holds every object: Deployments, Secrets, ServiceAccounts, CRDs, and the state of
everything the API server manages. Lose etcd and you have three idle machines.

## The three things that kill a small etcd

| Kill | Symptom | Fix |
|---|---|---|
| **quota exhausted** (default 2 GiB) | `etcdserver: mvcc: database space exceeded`, every write fails, reads still work — the cluster looks half alive | raise `quota-backend-bytes` (8 GiB here), `compact` + `defrag`, then `alarm disarm` |
| **no compaction** | the backend file grows without bound even when objects are deleted | `auto-compaction-mode: periodic`, `auto-compaction-retention: 1` (hourly) |
| **no defrag** | after compaction the file stays the same size (etcd allocates in place) — disk full with a small database | `etcdctl defrag` per member during a maintenance window; it blocks that member while it runs |
| disk latency | `etcd_disk_wal_fsync_duration_seconds` p95 > 25 ms → elections time out, apiserver 500s under load | dedicated SSD; never put etcd on a network filesystem |

The quota failure deserves emphasis because of how it presents: `kubectl get pods` works,
`kubectl apply` fails, and the error in the apiserver log is a generic 500. The alarm is
visible in `etcdctl endpoint status --cluster` and in the `etcd_server_alarms` metric —
which is why the alert on that metric is not optional.

## Sizing

| Cluster size | etcd data | Backend quota | Note |
|---|---|---|---|
| ≤ 50 nodes, ≤ 5k pods | 100–500 MB | 2 GiB | default works |
| 50–250 nodes | 1–2 GB | 8 GiB | what this directory sets |
| more | > 4 GB | 8 GiB + aggressive compaction | consider splitting clusters; a single etcd over ~8 GB has long restore times |

The number that matters operationally is **restore time**, not size: `etcdctl snapshot
restore` writes the whole backend to a new data dir. A 4 GB snapshot is minutes of
downtime; on slow disks, tens of minutes.

## Snapshot (the backup that actually exists)

```bash
sudo crictl exec $(sudo crictl ps -q --name etcd) etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /var/backups/etcd/snap-$(date +%F-%H%M).db

# verify BEFORE trusting it - an unverified snapshot is a file, not a backup
sudo crictl exec $(sudo crictl ps -q --name etcd) etcdctl snapshot status \
  /var/backups/etcd/snap-*.db -w table
```

`snapshot status` prints hash, revision, total keys and size. A snapshot whose status
fails is corrupt and non-zero exit; `../scripts/05-etcd-snapshot.sh` fails loudly rather than
leaving a file with a plausible name.

**Where the snapshot goes:** off the node, into `object-storage/silo`. A snapshot on
`/var/backups` of the machine whose disk dies is not a backup. Copy it and keep the last
N, with the revision in the filename.

## Restore (the procedure nobody has practised)

A restore is per-member and involves the **whole control plane**, not just etcd:

```bash
# ON ONE control plane node only. The others must be stopped or reset first, or you get
# two members with divergent state and no quorum.
sudo kubeadm reset -f                     # stops static pods, removes /etc/kubernetes
sudo rm -rf /var/lib/etcd

sudo crictl exec ... etcdctl snapshot restore /root/snap.db \
  --data-dir=/var/lib/etcd \
  --initial-cluster=cp1=https://10.10.10.11:2380 \
  --initial-advertise-peer-urls=https://10.10.10.11:2380 \
  --name=cp1

# bring the control plane back around the restored data
sudo kubeadm init --config init-config.yaml --ignore-preflight-errors=DirAvailable--var-lib-etcd
```

Then, and only then, the other control planes rejoin (`kubeadm join ... --control-plane`),
each with an **empty** `/var/lib/etcd` so they replicate from the restored member. Reusing
their old data dir is how you end up with a cluster that "restored" but cannot elect a
leader.

`../scripts/06-etcd-restore.sh` encodes exactly this, refuses to run when more than one etcd
is reachable, and prints the rejoin commands for the rest of the control plane.

## Defrag, when the file is bigger than the data

```bash
for ep in https://10.10.10.11:2379 https://10.10.10.12:2379 https://10.10.10.13:2379; do
  sudo crictl exec $(sudo crictl ps -q --name etcd) etcdctl \
    --endpoints=$ep --cacert=... --cert=... --key=... defrag
  sleep 10        # one member at a time; defrag blocks the member it runs on
done
```

Alert on fragmentation: `etcd_mvcc_db_total_size_in_bytes` vs
`etcd_mvcc_db_total_size_in_use_in_bytes` — a ratio above ~2 means defrag is due.

## What is in the snapshot, and what is not

| In | Out |
|---|---|
| every API object, including Secrets (encrypted only if you enabled encryption-at-rest) | container images, pod filesystems |
| ServiceAccount tokens (as Secrets) | PV data — that is Velero / the app's own dumps |
| CRDs and their objects | `/etc/kubernetes/pki` — the CA lives on disk, not in etcd |

That last row is the trap: an etcd restore on hosts whose `/etc/kubernetes/pki` is gone
gives you a cluster whose certificates no longer verify. **Back up `/etc/kubernetes/pki`
separately**, and treat the two backups as one unit.
