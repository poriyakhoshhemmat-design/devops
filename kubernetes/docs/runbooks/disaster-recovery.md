# Disaster recovery: etcd snapshot restore

The cluster's only irreplaceable state is etcd. Everything else is manifests in
git plus container images in a registry.

## What you need

- A recent etcd snapshot (`make etcd-snapshot`), off the node.
- SSH access to the control planes.
- The kubeadm config used at bootstrap (`kubeadm/config/init-config.yaml`).
- Accept that this is a **freeze**: no writes between snapshot and restore.

## Practice the restore, once a quarter

On a throwaway control-plane VM with the same kubeadm config:

```bash
systemctl stop kubelet
mv /var/lib/etcd /var/lib/etcd.broken
ETCDCTL_API=3 etcdctl snapshot restore /var/backups/etcd-YYYYmmdd-HHMMSS.db \
  --data-dir=/var/lib/etcd \
  --name=cp1 \
  --initial-cluster=cp1=https://10.10.10.11:2380 \
  --initial-advertise-peer-urls=https://10.10.10.11:2380 \
  --initial-cluster-token=etcd-cluster-1
chown -R etcd:etcd /var/lib/etcd
systemctl start kubelet
```

Then verify:

```bash
kubectl get nodes
kubectl -n demo get deploy
kubectl get --raw='/readyz?verbose' | tail -5
```

An untested restore is not a backup. Schedule the drill and put the result in
the runbook - date, duration, surprises.

## Real incident, single control plane

1. `systemctl stop kubelet` on cp1 (stops the API server static pod).
2. Move the broken data dir aside - never delete it before the restore succeeds.
3. `etcdctl snapshot restore` as above.
4. `systemctl start kubelet`; the static pods come back from /etc/kubernetes/manifests.
5. `kubectl get nodes` - if the API answers but nodes are NotReady, wait for
   kubelet on the workers (they reconnect on their own).

## Real incident, HA (3 control planes)

Restore cp1 with `--initial-cluster` containing only cp1, start it, then
re-add cp2/cp3 as fresh members:

```bash
# on cp1 after restore
ETCDCTL_API=3 etcdctl member add cp2 --peer-urls=https://10.10.10.12:2380
# on cp2, with an empty data dir:
ETCDCTL_API=3 etcdctl --endpoints=https://10.10.10.11:2379 \
  --cacert=... --cert=... --key=... member add cp2 --peer-urls=https://10.10.10.12:2380
```

Adding members to a cluster with a stale member list is the usual way to make a
bad situation worse: remove the old member IDs first (`member list`,
`member remove`), then join fresh ones.

## What is NOT in this repo's DR scope

- **Application data**: engines live in [`relational/`](../../../relational) — single-node stacks
  in `relational/single-node/`, HA topologies in `relational/cluster/` — and in
  [`nosql/`](../../../nosql) for Redis and MongoDB. Their restore is independent of etcd and
  usually the longer outage: `relational/runbooks/restore-drill.md` is the procedure.
- **Certificates**: a restored cluster keeps `/etc/kubernetes/pki`. If those are
  lost, `kubeadm init phase certs all` regenerates them, but every kubeconfig
  and service account token in the cluster is now invalid.
