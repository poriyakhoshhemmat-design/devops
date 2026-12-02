# manifests — the objects a service needs, grouped by concern

This directory was called `production/`, which was wrong: it does not describe an
environment, and nothing in it is specific to one. These are **reference manifests** you
copy into a service — every object a production workload actually needs, each directory a
self-contained kustomization, each with a README that says what breaks without it.

`apps/` next door is one demo workload wired for `kustomize` overlays. This is the library.

The names carry no numbers on purpose. The old `01-workloads … 09-autoscaling` prefixes
implied an apply sequence, and only the first few entries are genuinely order-dependent
(namespace before anything namespaced, RBAC before the pod that uses the ServiceAccount,
default-deny last). The rest are independent: `autoscaling` is not "applied after
observability", it is a different concern.

```
workloads/      Namespace, Deployment, StatefulSet, DaemonSet, Job, CronJob
ha/             topology spread, anti-affinity, PDB, priority classes, HPA
routing/        Service types, nginx Ingress with canary, Gateway API HTTPRoute
rbac/           ServiceAccounts and least-privilege Roles, CI deployer, on-call reader
netpol/         default-deny in both directions, then explicit allows
security/       restricted Pod Security, hardened securityContext, external secrets
storage/        StorageClass, PVC, StatefulSet volumeClaimTemplates, VolumeSnapshot
observability/  ServiceMonitor, SLO burn-rate PrometheusRule
autoscaling/    HPA (CPU + custom), VPA, KEDA
```

Every directory is a standalone kustomization you can apply to a cluster:

```bash
kubectl apply -k kubernetes/manifests/workloads
# or the whole set, in order:
for d in workloads ha routing rbac netpol security storage observability autoscaling; do
  kubectl apply -k "kubernetes/manifests/$d"
done
```

## The order is load-bearing

| Step | Directory | Why it has to be this order |
|---|---|---|
| 1 | `workloads` | the namespace and the objects; every other directory is namespaced |
| 2 | `ha` | PDB and priority classes must exist **before** the first drain, not after it |
| 3 | `routing` | Ingress needs the Service; the Service needs the pod labels |
| 4 | `rbac` | a workload's ServiceAccount must exist before the pod references it |
| 5 | `storage` | the StorageClass must exist before a PVC requests it, or it stays Pending forever |
| 6 | `netpol` | default-deny **after** the baseline, or you cut off your own deploy traffic |
| 7 | `security` | PSS labels on an existing namespace do not evict running pods; new pods are rejected instead |
| 8 | `observability` | needs the Prometheus Operator's CRDs, which is why it is not in `make manifests` |
| 9 | `autoscaling` | HPA needs metrics-server; VPA/KEDA need their own operators |

## What is validated, and what is not

| Check | Covers |
|---|---|
| `kubeconform -strict -kubernetes-version 1.30.0` | every core object here (Deployment, StatefulSet, DaemonSet, Job, CronJob, Service, Ingress, PDB, priority class, RBAC, NetworkPolicy, PV/PVC, HPA) |
| `kubeconform -ignore-missing-schemas` | the CRD objects (ServiceMonitor, PrometheusRule, VPA, KEDA ScaledObject, HTTPRoute, VolumeSnapshot, ExternalSecret) — **schema not verified**, only that they parse and carry the expected apiVersion/kind |

The second row is a real limitation and is repeated in each README that ships a CRD:
`kubeconform` has no schema for those unless you supply one, so "valid" there means
"structurally plausible", not "accepted by the API server". Install the CRDs
(`make addons`, or the operator) and let `kubectl apply --dry-run=server` be the final
word.

## The three things teams forget, in order of how much they hurt

1. **A PodDisruptionBudget with `maxUnavailable: 1` and 1 replica blocks every drain.**
   The node never empties, the upgrade stalls at 03:00, and `kubectl drain` waits
   forever. A PDB only makes sense with `replicas >= 2`.
2. **`terminationGracePeriodSeconds` shorter than the app's own shutdown.** Kubernetes
   sends SIGTERM, waits, then SIGKILL. An app that needs 30 s to finish a request gets
   killed at 30 s only if the grace period is longer than 30 s — the default 30 is a
   coin flip.
3. **NetworkPolicy is additive and namespace-scoped by selector, not by name.** Two
   policies that both select a pod are OR'd; writing a second "allow" does not narrow
   the first. Isolation comes from a **default-deny** you then widen, never from
   stacking allows.
