# 05 — workers: join, label, and what "Ready" really means

## Join

```bash
# on a control plane: a join command that includes the CA hash
kubeadm token create --print-join-command
#   kubeadm join 10.10.10.10:6443 --token x9z3k1.8f2a... \
#     --discovery-token-ca-cert-hash sha256:4f0c...

# on the worker, with the config file (so the socket, node-ip and kubelet args are pinned)
sudo kubeadm join --config /root/join-worker.yaml
```

The token is a Secret: `<id>.<secret>`, 6 + 16 characters, 24h TTL, stored as
`bootstrap-token-x9z3k1` in `kube-system`. The CA hash is what stops a node from joining
whatever answers on the IP.

## The join sequence, so failures make sense

1. **discovery** — read `cluster-info` from the API server (unauthenticated), compare the
   CA hash, receive the cluster's `kubeadm-config`.
2. **TLS bootstrap** — present the token as a bearer credential, receive a kubelet client
   certificate via the CSR API. `system:bootstrappers:kubeadm:default-node-token` is
   auto-approved by a built-in ClusterRoleBinding; nothing manual.
3. **kubelet starts** with `/var/lib/kubelet/config.yaml` and registers a Node object.
4. **node waits for a CNI.** The kubelet reports `NetworkReady=false` and the node sits
   `NotReady` with `runtime network not ready: cni config uninitialized` — this is the
   normal state until the CNI's DaemonSet schedules, and on a fresh cluster it is the
   DaemonSet that cannot schedule because there is no CNI. The first node therefore always
   needs the CNI applied manually.

## What "Ready" is composed of

`kubectl get nodes` shows a condition, not a state of grace. Ready is false while any of:

| Check | Failure looks like |
|---|---|
| `NetworkReady` | no CNI, or the CNI DaemonSet did not schedule (taint mismatch) |
| `MemoryPressure` | the kubelet is evicting; the node accepts no new pods |
| `DiskPressure` | `/var/lib/containerd` or `/var/log/pods` full — image GC did not keep up |
| `PIDPressure` | fork bomb / a container leaking processes |
| `Ready` | the kubelet cannot reach the API server: `journalctl -u kubelet` says `dial tcp 10.10.10.10:6443: connect: no route to host` |

A node that flaps Ready every few minutes is almost always `DiskPressure` from container
logs (`containerLogMaxSize` in the KubeletConfiguration is the fix) or a kubelet that
cannot reach the VIP — check whether the VIP still has an owner.

## Labels and taints after join

```bash
# labels: how the scheduler picks hardware
kubectl label node worker1 node.lab.internal/storage=ssd
kubectl label node worker2 node.lab.internal/pool=general

# taints: how you keep workloads off a node
kubectl taint node worker3 maintenance=true:NoSchedule

# verify what a pod would see
kubectl get nodes -L node.lab.internal/storage
kubectl describe node worker1 | sed -n '/Taints/,/Unschedulable/p'
```

`JoinConfiguration` has **no** `labels` field (kubeadm rejects it with
`unknown field "nodeRegistration.labels"`). Labels are applied after join, or with the
deprecated `--node-labels` kubelet flag — prefer `kubectl label`, because it is visible in
git-adjacent tooling and re-appliable.

## Draining, the part that hangs

```bash
kubectl drain worker1 --ignore-daemonsets --delete-emptydir-data --timeout=300s
```

| Hang | Cause |
|---|---|
| `cannot evict pod as it would violate the pod's disruption budget` | a PDB with `minAvailable` equal to the replica count; scaling up or `--disable-eviction` (unclean) are the options |
| `daemonset ... missing node affinity` | old DaemonSets without `nodeSelector`; `--ignore-daemonsets` is required |
| `pod has no controller` | a bare pod; it will not reschedule, `--force` deletes it for good |
| long, then `error when evicting pods/...: context deadline exceeded` | a termination grace period of 30s × many pods; the drain is working, just slowly |

After maintenance: `kubectl uncordon worker1`. Forgetting it is why a node sits empty while
the others are full.

## Removing a worker

```bash
kubectl drain worker1 --ignore-daemonsets --delete-emptydir-data
kubectl delete node worker1
# on the host:
sudo kubeadm reset -f
sudo rm -rf /etc/cni/net.d /var/lib/containerd /var/lib/kubelet
```

Order matters for a StatefulSet: drain first so the pod terminates cleanly (and its PVC
detaches), delete the node second. Reversing it leaves volumes attached to a node object
that no longer exists, and the next schedule waits for a detach that never completes.

## Adding capacity without joining

Two things people reach for before adding a node:

- **vertical**: raise pod limits — fine until the node's allocatable is the constraint, and
  then the pod does not fit anywhere and stays Pending with `0/6 nodes are available: 6
  Insufficient memory`.
- **overcommit**: more replicas than the node can actually run — the scheduler packs by
  requests, so this "works" until the first traffic spike, when the kernel OOM-kills
  something. `LimitRange` + `ResourceQuota` in `platform/limits` is the honest answer: the
  requests are the contract.
