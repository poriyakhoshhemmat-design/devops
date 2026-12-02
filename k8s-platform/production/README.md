# production — the manifests you copy, and the reasons behind each line

`apps/` shows one demo workload. This directory is the reference set: the objects a
production service actually needs, grouped by concern, each with a README that says
what breaks without it.

```
01-workloads/      Namespace, Deployment, StatefulSet, DaemonSet, Job, CronJob
02-ha/             topology spread, anti-affinity, PDB, priority classes, HPA
03-routing/        Service types, nginx Ingress with canary, Gateway API HTTPRoute
04-rbac/           ServiceAccounts and least-privilege Roles, CI deployer, on-call reader
05-netpol/         default-deny in both directions, then explicit allows
06-security/       restricted Pod Security, hardened securityContext, external secrets
07-storage/        StorageClass, PVC, StatefulSet volumeClaimTemplates, VolumeSnapshot
08-observability/  ServiceMonitor, SLO burn-rate PrometheusRule
09-autoscaling/    HPA (CPU + custom), VPA, KEDA
```

Every directory is a standalone kustomization you can apply to a cluster:

```bash
kubectl apply -k k8s-platform/production/01-workloads
# or the whole set, in order:
for d in 01-workloads 02-ha 03-routing 04-rbac 05-netpol 06-security 07-storage 08-observability 09-autoscaling; do
  kubectl apply -k "k8s-platform/production/$d"
done
```

## The order is load-bearing

| Order | Why |
|---|---|
| 01 namespace | everything else is namespaced; a missing namespace makes 40 apply errors look like 40 separate bugs |
| 02 HA | PDB and priority classes must exist **before** the first drain, not after |
| 03 routing | Ingress needs the Service; the Service needs the pod labels |
| 04 RBAC | a workload's ServiceAccount must exist before the pod references it |
| 05 netpol | default-deny **last** among the baseline, or you cut off your own deploy traffic |
| 06 security | PSS labels on an existing namespace do not evict running pods; new pods are rejected instead |
| 07–09 | storage before autoscaling (HPA needs metrics; StatefulSets need the class) |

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
