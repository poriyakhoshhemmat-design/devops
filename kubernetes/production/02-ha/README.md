# 02 — high availability: what is actually under your control

"HA" in Kubernetes is not a checkbox. It is four independent properties, and a cluster
can satisfy three and still be down during a node drain.

| Property | Object | Fails as |
|---|---|---|
| more than one copy, on more than one node | `replicas` + topology spread / anti-affinity | all 3 replicas on one node; a reboot takes the service down |
| a floor during voluntary disruption | PodDisruptionBudget | `kubectl drain` evicts everything at once |
| the right things evicted first | PriorityClass | the monitoring agent survives, your payment API does not |
| capacity that follows load | HorizontalPodAutoscaler | 3 replicas at 100% CPU for six hours, then an OOM |

## Scheduling: spread beats anti-affinity, and both beat luck

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: topology.kubernetes.io/zone   # or kubernetes.io/hostname
    whenUnsatisfiable: ScheduleAnyway          # DoNotSchedule on a 3-zone cluster
```

`whenUnsatisfiable` is the whole decision:

| Value | Effect |
|---|---|
| `DoNotSchedule` | hard: a pod stays `Pending` rather than land unevenly. Correct across zones, dangerous on a small cluster where it can block a rollout |
| `ScheduleAnyway` | soft: prefers spread, always schedules. Correct for a 2-node lab or a single zone |

Pod **anti-affinity** (`requiredDuringSchedulingIgnoredDuringExecution`) is the older
tool: it says "never with another of me on this node", which is exactly what you want
for a 2-replica service and exactly what blocks a 3-replica rollout on 2 nodes. Spread
constraints degrade gracefully; anti-affinity does not.

## PodDisruptionBudget: the object that saves and stalls upgrades

```yaml
minAvailable: 2       # with replicas: 3 → one pod may be evicted at a time
# or
maxUnavailable: 1     # equivalent here, clearer intent for larger fleets
```

| Situation | PDB result |
|---|---|
| `replicas: 3`, `minAvailable: 2`, drain | one pod at a time, service stays up |
| `replicas: 1`, `minAvailable: 1`, drain | **blocks forever** — the node never empties. This is the classic 03:00 upgrade hang |
| `replicas: 2`, `minAvailable: 50%`, node lost (involuntary) | PDB does not apply; the scheduler replaces the pod when a node appears |
| `maxUnavailable: 0` | nothing may be evicted; combined with a drain, a permanent stall |

A PDB protects **voluntary** disruption (drain, upgrade). It does nothing for a node
that dies — that is what replicas and spread are for.

## PriorityClass: decide what dies first under pressure

| Class | Value | Used for |
|---|---|---|
| `system-cluster-critical` | 2000000000 | control-plane components (built in) |
| `system-node-critical` | 2000000001 | CNI, kube-proxy, log shipper (built in) |
| `production-critical` | 1000000 | payment/auth APIs — preempt lower pods when the node is full |
| `production-standard` | 100000 | normal services |
| `batch-low` | 1000 | CronJob-heavy work, first to be preempted |

Without a priority class, the eviction order is essentially "whichever pod the kubelet
picks". A batch job can evict your API. With one, the scheduler preempts the batch job.

## HPA: the two numbers people get wrong

1. **`averageUtilization` is a percentage of `requests`, not of the limit.** A pod with
   `requests.cpu: 200m` at 60% utilization is using 120m — well under a 1-core limit,
   so the HPA scales while the pod looks idle to a human reading `kubectl top`.
2. **Scale-up is fast, scale-down is deliberately slow** (`stabilizationWindowSeconds`
   default 300 s). Decreasing it makes the replica count oscillate, which is worse than
   running one replica too many.

`behavior` in this repo: scale up by 100% or 4 pods per minute (whichever is larger),
scale down by one pod per 5 minutes. That is the shape that avoids both a slow reaction
to a spike and a flapping replica count.
