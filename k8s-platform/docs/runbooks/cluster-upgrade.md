# Cluster upgrade (kubeadm, one minor version at a time)

Kubernetes supports upgrading one minor version at a time (`1.30` -> `1.31`, never
`1.30` -> `1.32`). Control plane first, one node at a time, then workers.

## Before touching anything

```bash
kubectl version -o json | jq '.serverVersion.gitVersion'
kubeadm version -o short
kubectl -n kube-system get pods   # all Ready
```

1. Read the release notes for removed APIs: `kubectl api-resources` and
   `kubectl get --raw /metrics | grep apiserver_request_total | grep deprecated`.
2. Check the addon compatibility matrix (ingress-nginx, cert-manager,
   kube-prometheus-stack each pin supported versions in their own charts).
3. etcd snapshot, and confirm you can restore it (see `disaster-recovery.md`).

```bash
make etcd-snapshot            # run on a control-plane node
kubectl -n kube-system get cm kubeadm-config -o yaml > kubeadm-config-backup.yaml
```

## Upgrade the first control plane

```bash
apt-get update && apt-get install -y --allow-change-held-packages kubeadm=1.31.*
kubeadm upgrade plan
kubeadm upgrade apply v1.31.x
apt-get install -y --allow-change-held-packages kubelet=1.31.* kubectl=1.31.*
systemctl daemon-reload && systemctl restart kubelet
kubectl get nodes
```

## Remaining control planes and workers

```bash
# on each control plane
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
apt-get install -y kubeadm=1.31.*
kubeadm upgrade node
apt-get install -y kubelet=1.31.* kubectl=1.31.*
systemctl daemon-reload && systemctl restart kubelet
kubectl uncordon <node>

# on each worker
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
apt-get install -y --allow-change-held-packages kubelet=1.31.* kubeadm=1.31.*
kubeadm upgrade node
systemctl daemon-reload && systemctl restart kubelet
kubectl uncordon <node>
```

## Verify

```bash
kubectl get nodes -o wide                 # same version everywhere
kubectl -n kube-system get pods           # all Running, no CrashLoopBackOff
kubectl get --raw='/readyz?verbose' | tail -5
kubectl -n demo rollout status deploy/demo-api
```

## Rollback

There is no `kubeadm downgrade`. The real rollback path is:

- kubelet/kubeadm binary rollback on a node that has not yet joined the new
  version - possible while the control plane is still mixed.
- Full cluster rollback = restore etcd snapshot into a rebuilt control plane
  (`disaster-recovery.md`). Treat that as an outage, because it is one.

## Keeping it boring

- Upgrade staging first and run the same `make validate` + smoke test there.
- Never upgrade two components in the same window (K8s + CNI + addon chart).
- Pin kubelet with `apt-mark hold kubelet kubeadm kubectl` between windows, or
  a routine `apt upgrade` will move a node out of version skew.
