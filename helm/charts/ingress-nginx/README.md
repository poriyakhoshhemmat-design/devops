# ingress-nginx

**Chart:** `ingress-nginx/ingress-nginx` 4.12.1 — the community NGINX ingress controller.
**Why:** every other release is useless if traffic cannot reach it. This is the single
component whose unavailability is a total outage, so it is the one to make boring.

## What the values change, and why

| Value | Default | Here | Prevents |
|---|---|---|---|
| `replicaCount` | 1 | 3 | a node drain taking the entry point down |
| `kind` | Deployment | DaemonSet + `hostPort` | needing a cloud LB on bare metal |
| `image.registry` | `registry.k8s.io` | Nexus `:5001` | an unreachable registry in an offline cluster |
| `config.proxy-body-size` | `1m` | `8m` | uploads failing with 413 that look like app bugs |
| `config.use-forwarded-headers` | `false` | `true` | rate limits and logs keyed on the LB's IP |
| `admissionWebhooks.replicas` | 1 | 2 | the webhook being down, which blocks **all** Ingress updates |
| `metrics.serviceMonitor` | off | on | flying blind on 499/503 rates |

## The three failure modes worth knowing

1. **The admission webhook is a cluster-wide dependency.** `failurePolicy: Fail` means an
   unreachable webhook rejects every `Ingress` create/update, including the ones that
   would fix it. Two replicas, and know the escape hatch:
   `kubectl delete validatingwebhookconfiguration ingress-nginx-admission` (then reinstall
   it — deleting it does not delete the controller).
2. **`hostPort` + `LoadBalancer` together** binds :80 twice and one of them silently
   gets nothing. Choose one topology.
3. **`proxy-body-size` is per-Ingress too.** The ConfigMap sets the cluster default; an
   individual Ingress annotation overrides it, which is how one app keeps a 1 MB limit
   nobody remembers setting.

## Upgrade notes

- Controller minor upgrades change the NGINX config template. Rendering first
  (`helmfile diff`) is not optional: a config the controller rejects leaves old pods
  running with the old config while new pods crash-loop.
- CRDs: ingress-nginx has none, but the admission webhook certificates are rotated by a
  Job at upgrade time. That Job runs as part of the release — a `--wait` timeout here is
  usually the Job, not a crash.

## Verify

```bash
kubectl -n ingress-nginx get pods -o wide          # one per node when DaemonSet
kubectl -n ingress-nginx get svc                   # admission webhook has endpoints
curl -sI http://<vip>/ -H 'Host: shop.example.com' # 308 to https, not 404
# the controller exposes its own metrics; check 499/5xx before blaming the app
```
