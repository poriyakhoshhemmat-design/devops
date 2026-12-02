# Draining and cordoning a node

Cordoning stops new scheduling; draining evicts what is there. Both are safe
only if the workloads can move - check that before you start.

## Pre-flight

```bash
# Does every workload on this node have somewhere to go?
kubectl get pods -A -o wide --field-selector spec.nodeName=<node>
kubectl get pdb -A
kubectl get pvc -A | grep <node>       # local-path / hostPath volumes pin pods
kubectl top nodes
```

Blockers that will hang a drain forever:

| Symptom | Cause | Fix |
|---|---|---|
| `Cannot evict pod as it would violate the pod's disruption budget` | PDB minAvailable >= ready replicas | scale up, then drain |
| Pod stuck `Terminating` | finalizer or a preStop hook that never exits | `kubectl delete pod --grace-period=0 --force` (only after confirming) |
| `local-path` PVC in use | volume is node-local | scale the StatefulSet down, migrate, or accept downtime |
| DaemonSet pods | evicted by design | keep `--ignore-daemonsets` |

## Drain

```bash
kubectl cordon <node>
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data --timeout=300s
kubectl get pods -A -o wide --field-selector spec.nodeName=<node>   # only DS should remain
```

`--delete-emptydir-data` discards emptyDir contents - that includes the
`/tmp` memory volume in `apps/base/deployment.yaml`. For a StatefulSet, shut it
down cleanly first:

```bash
kubectl -n <ns> scale statefulset/<name> --replicas=0
```

## Maintenance on the node

```bash
systemctl stop kubelet            # optional: prevents the node flapping
apt-get update && apt-get upgrade -y    # or reboot
systemctl start kubelet
```

## Bring it back

```bash
kubectl uncordon <node>
kubectl get nodes -o wide         # Ready + correct version
# scale StatefulSets back up one at a time, verify replication, then the next
```

Verify the workloads actually rescheduled:

```bash
kubectl -n demo rollout status deploy/demo-api
kubectl get pods -o wide -n demo | grep demo-api
```

## Eviction settings that decide the outcome

On each node, kubelet `evictionHard` (see `kubeadm/config/init-config.yaml`) sets
`memory.available=200Mi`, `nodefs.available=10%`, `imagefs.available=15%`.
A node under memory pressure evicts BestEffort pods first - your Deployment
requests/limits decide the order. That is the real reason to set them.
