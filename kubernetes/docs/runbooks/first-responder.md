# First responder

Fast triage order for a kubeadm cluster. Ten minutes of method beats an hour of
`kubectl describe` on random pods.

## 1. Is the API answering at all?

```bash
kubectl cluster-info
kubectl get --raw='/readyz?verbose' | tail -20
```

`readyz` failing on `etcd` or `postgresql`-style entries tells you which
component is unhealthy. If the API is unreachable entirely, go to the control
plane node and read the static pod logs:

```bash
crictl ps -a | grep -E 'kube-apiserver|etcd|kube-controller|kube-scheduler'
crictl logs --tail=100 "$(crictl ps -a --name kube-apiserver -q | head -1)"
journalctl -u kubelet -n 200 --no-pager
```

## 2. Are the nodes Ready?

```bash
kubectl get nodes -o wide
kubectl describe node <node> | sed -n '/Conditions:/,/Addresses:/p'
```

`NotReady` + `kubelet stopped posting node status` is almost always kubelet or
containerd, not Kubernetes. On the node: `systemctl status kubelet containerd`,
`journalctl -u kubelet -n 100`.

Watch for `MemoryPressure` / `DiskPressure` / `PIDPressure` - those evict pods
before anything else in this runbook matters.

## 3. What is broken, right now?

```bash
kubectl get pods -A --field-selector=status.phase!=Running | grep -v Completed
kubectl get events -A --sort-by=.lastTimestamp | tail -30
kubectl get --raw /metrics | grep apiserver_request_total | head
```

Read the events tail first: `FailedScheduling`, `FailedMount`, `OOMKilled` and
`Evicted` point at very different subsystems.

## 4. Capacity and disruption

```bash
kubectl top nodes
kubectl get pdb -A            # blocks drains when misconfigured
kubectl get hpa -A            # MAXED at maxReplicas means a real bottleneck
kubectl -n demo rollout status deploy/demo-api
```

## 5. etcd health (control plane only)

```bash
ETCDCTL_API=3 etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  endpoint health --cluster
ETCDCTL_API=3 etcdctl ... endpoint status --cluster -w table   # db size vs 8Gi quota
```

etcd is the cluster. If `db size` approaches the quota, compaction and defrag
are the fix - not more replicas.

## Escalation order

1. Fix what pages (the alert names the service).
2. Stabilise: scale up, roll back, drain - in that order of preference.
3. Only then investigate root cause, and write it in the postmortem.
