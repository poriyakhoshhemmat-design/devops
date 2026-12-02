# argocd

**Chart:** `argo/argo-cd` 7.7.11 (Argo CD 2.13.3). **Why:** it is the mechanism that keeps
"what is in the cluster" equal to "what is in git" — including the 12 charts in this
directory.

## What matters here

| Value | Why |
|---|---|
| `controller/repoServer/server/applicationSet replicas: 2` | one replica of any of these is a deploy outage; HA of the *workloads* is unaffected, which is the point of GitOps |
| `redis-ha.enabled: true` | Argo caches app state in Redis; a single Redis restart re-reconciles every Application at once |
| `server.insecure: true` + ingress TLS | one certificate (cert-manager) instead of two to rotate |
| `policy.default: role:readonly` | a new team member sees everything and can change nothing until granted |
| `resource.exclusions` / namespace policy | an Argo mistake must not be able to break kube-system |

## The operational reality

1. **GitOps does not remove the need for a plan.** A bad commit still deploys; what
   changes is that it deploys *everywhere, consistently*, and the revert is another
   commit. Sync windows and PR gates are the controls, not "we can always roll back".
2. **`selfHeal` hides drift — and also fixes real breakage.** With `selfHeal: true`, a
   `kubectl edit` is silently reverted within 3 minutes: good for humans, catastrophic
   during an incident when you are editing a Deployment to debug it. Know the pause
   command: `argocd app set <app> --sync-policy none`.
3. **App-of-apps is a bootstrap loop waiting to happen.** Argo must not manage the chart
   that installed Argo. Install it with helmfile (as `helmfile.yaml` does), then let it
   adopt everything else.
4. **CRDs and Argo.** Argo will happily delete a CRD if it manages it and the file is
   removed — taking every CR with it. Either exclude CRDs from Argo (`PruneLast`,
   `SkipDryRunOnMissingResource`) or manage them out of band.

## Bootstrap order

```bash
# 1. install Argo (helmfile handles this last, after the charts it will adopt)
helmfile -e prod apply --selector name=argocd
# 2. get the initial password, log in, then change it via OIDC and disable the local admin
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
# 3. hand over: the app-of-apps adopts the rest
kubectl apply -f argocd/app-of-apps.yaml
```

## Verify

```bash
kubectl -n argocd get pods                       # 2 each: controller, server, repo-server, appset, redis
argocd app list                                  # every app Synced + Healthy
argocd app get <app> --show-operation            # what a stuck sync is actually doing
# the check that matters: the cluster matches git
for a in $(argocd app list -o name); do argocd app get "$a" -o json | jq -r '"\(.metadata.name) \(.status.sync.status) \(.status.health.status)"'; done
```
