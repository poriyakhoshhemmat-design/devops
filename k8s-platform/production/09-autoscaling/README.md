# 09 — autoscaling: pods, nodes, and the metric that matters

Three autoscalers, three different scopes, and using the wrong one is why clusters
"autoscale" into a wall.

| Scaler | Scales | Trigger | Fails as |
|---|---|---|---|
| **HPA** | replicas of a workload | CPU/memory or a custom metric | scales on CPU while the bottleneck is a queue, so it adds pods that wait |
| **VPA** | the requests/limits of a pod | observed usage history | restarts the pod to apply a new request — fine for a job, disruptive for a service |
| **Cluster Autoscaler / Karpenter** | nodes | pods that cannot schedule | adds nodes for pods that asked for 32Gi on a 16Gi node |
| **KEDA** | replicas, from an event source | queue length, Kafka lag, cron | a broken scaler holds the replica count at `min`, silently |

## HPA on CPU is the wrong metric when the workload is not CPU-bound

```yaml
# Business metric: a request queue. `Pods` type = each pod's metric, averaged.
- type: Pods
  pods:
    metric: { name: orders_pending }
    target: { type: AverageValue, averageValue: "20" }
```

CPU is a proxy: it works when the app is compute-bound and misleads when it is waiting
on a database, an external API, or a queue. The honest signal is "work not yet done"
(queue depth, lag, in-flight requests). KEDA exists to read those sources without
writing a custom-metrics adapter yourself.

## The interaction that bites: HPA + PDB + cluster capacity

```
HPA wants 12 replicas
  → 4 pods Pending (no node has room)
  → Cluster Autoscaler adds a node (60–90 s, or minutes on bare metal)
  → during that window, a drain or a node failure has no spare capacity
```

Two consequences: the HPA `maxReplicas` must fit in the cluster's **headroom**, not in
its total capacity, and `minReplicas` must satisfy the PDB (3 replicas, `minAvailable:
2` → at least 3 pods at all times).

## VPA: for the workloads that can restart

VPA recommends and applies requests. In `Auto` mode it **evicts the pod** to change them,
so:

| Workload | VPA mode |
|---|---|
| a batch Job / CronJob | `Auto` — restarting is free |
| a stateful single-replica thing | `Initial` (set at creation, never changed) |
| a service under HPA | **do not run VPA on the same metric** — they fight, and the HPA reads the moving requests it is scaling on |

The useful mode for a service is VPA in `Off` (recommendations only): read them, put the
numbers in git, and review the diff in the PR. That is capacity planning with a paper
trail instead of a controller changing production at 02:00.

## KEDA: scale to zero, and scale on anything

`ScaledObject` wraps a Deployment and adds triggers. What plain HPA cannot do:

- scale to **zero** replicas (no traffic → no pods → no cost, and a cold start you accept)
- read an arbitrary source (Prometheus, Kafka, RabbitMQ, S3, cron)
- hold a scale-to-zero deployment back with `minReplicaCount`

The trap is the `HPA` KEDA creates: if the scaler is broken (a bad Prometheus query, an
unreachable broker), the object reports an error and the deployment stays at `min`. Add
an alert on `keda_scaler_errors_total`, or "the queue grew and nothing scaled" is your
next incident.

## Capacity, in one paragraph

Autoscaling multiplies whatever capacity planning you did. A cluster with 30% headroom
can absorb an HPA doubling; one at 95% turns "scale up" into "Pending pods + a pager".
Compute `maxReplicas × requests` for every workload, compare it with allocatable, and
keep at least one node's worth of slack (`--scale-down-utilization-threshold` on the
Cluster Autoscaler, `consolidation` settings on Karpenter).
