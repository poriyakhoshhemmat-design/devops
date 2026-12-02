# 01 — the five workload kinds, each with the fields that matter

One file per kind would be tidier; they live together so the *differences* are visible
side by side. Every one of these carries the fields a generator (or `kubectl create`)
omits and a production review must add.

## Deployment

```yaml
spec:
  replicas: 3
  strategy:
    type: RollingUpdate
    rollingUpdate: { maxSurge: 1, maxUnavailable: 0 }   # never drop below the PDB
  minReadySeconds: 10                                    # a pod must stay Ready 10s before it counts
  revisionHistoryLimit: 5
  progressDeadlineSeconds: 600                           # fail loudly instead of hanging forever
```

| Field | Without it |
|---|---|
| `maxUnavailable: 0` | a rollout can take every replica down at once on a 3-replica service with a tight PDB |
| `minReadySeconds` | a pod that is Ready for 200 ms then crashes is counted as a successful deploy |
| `progressDeadlineSeconds` | a stuck rollout reports "Progressing" forever and nobody is paged |
| `readinessProbe` | traffic arrives before the app can serve it |
| `startupProbe` | a slow JVM boot gets killed by the liveness probe, in a loop |
| `livenessProbe` | a deadlocked process keeps its endpoint and serves 500s |
| `resources.requests` | the scheduler packs pods by luck; one pod starves the node |
| `securityContext` | the container runs as root with a writable filesystem |

## StatefulSet

Differs from a Deployment in exactly three ways that matter: **stable identity**
(`shop-cache-0`, `-1`), **ordered rollout** (highest ordinal first), and **a PVC per
pod** through `volumeClaimTemplates`. Deleting the StatefulSet does not delete those
PVCs — that is a feature (data survives a mistake) and a trap (a re-create with a
smaller volume silently keeps the old one).

`podManagementPolicy: Parallel` is right when the members do not need each other
(a cache cluster) and wrong when they do (a database that must bootstrap one at a time).

## DaemonSet

One pod per node — log shippers, node exporters, CNI agents. Two rules: a
`tolerations` block that matches the taints you actually use (or it skips the nodes you
care about), and `updateStrategy: RollingUpdate` with `maxUnavailable: 10%` so an
upgrade does not restart the agent on every node simultaneously.

## Job / CronJob

| Field | Why it exists |
|---|---|
| `backoffLimit` | retries before giving up; `6` is the default, `0` for "run once, never retry" |
| `activeDeadlineSeconds` | a hung migration that never finishes must be killed by the platform, not a human |
| `ttlSecondsAfterFinished` | without it, every job pod stays in `Completed` forever and clutters `kubectl get pods` |
| `concurrencyPolicy: Forbid` | the backup that takes 70 minutes must not start a second copy at minute 60 |
| `startingDeadlineSeconds` | after a control-plane outage, a missed schedule fires a burst of catch-up jobs |
| `restartPolicy: OnFailure` | a Job with `Always` is rejected |

A migration Job is deliberately **not** a Helm hook or an init container: it must be
able to run and fail independently, and its logs must outlive the deploy.
