# 03 — routing: Service, Ingress, Gateway API

Three layers, three different jobs, and most production incidents live in the gaps
between them.

```
client ──▶ Ingress (L7, host/path, TLS)  ──▶ Service (L4, VIP, endpoints) ──▶ pods
            Gateway API (successor)          headless for StatefulSets
```

## Service: pick the type deliberately

| Type | What it gives | Use |
|---|---|---|
| `ClusterIP` | a stable VIP inside the cluster | **the default**: Ingress routes to it, other services call it |
| `ClusterIP: None` (headless) | DNS returns the pod IPs, no VIP | StatefulSets (`shop-cache-0.shop-cache-headless`), client-side load balancing |
| `NodePort` | a port on every node | only for a bare-metal load balancer or a lab. 30000–32767, and it bypasses your Ingress rules |
| `LoadBalancer` | a cloud LB per service | one per **Ingress controller**, not per app — otherwise you buy an LB for every service |
| `ExternalName` | a CNAME to an external host | migrating a managed database in; the client keeps one DNS name |

Two fields that change behaviour quietly:

- `sessionAffinity: ClientIP` — sticky sessions. Needed for a legacy app with in-memory
  session state; harmful for stateless apps (it defeats even load balancing and breaks
  rolling updates, because clients pin to a pod that is about to be killed).
- `publishNotReadyAddresses: true` — on a headless service, makes DNS return pods that
  are not Ready. Required for the *bootstrap* of a stateful cluster (member 0 must find
  member 1 before either is Ready), dangerous everywhere else.

## Ingress: one controller, many routes

The Ingress object is only a set of rules; the controller does the work. This repo uses
ingress-nginx, so every annotation below is an nginx-controller annotation.

| Need | Annotation | Default if you omit it |
|---|---|---|
| TLS | `cert-manager.io/cluster-issuer` + a `tls:` block | plaintext |
| body size | `nginx.ingress.kubernetes.io/proxy-body-size: "8m"` | **1 MB** — uploads fail with 413 and it looks like an app bug |
| upstream timeout | `proxy-read-timeout: "60"`, `proxy-send-timeout` | 60s, and a slow endpoint returns 504 |
| rate limit | `limit-rps: "20"`, `limit-burst: "40"` | none; one client can saturate the pod |
| redirect | `ssl-redirect: "true"`, `force-ssl-redirect` | none |
| rewrite | `rewrite-target: /$2` with a regex path | none |

## Canary: two ways, and the difference matters

**nginx canary annotations** (this directory) — a second Ingress with
`canary: "true"`, `canary-weight: "10"`, and the same host. Traffic splits 90/10 at the
proxy; no app change, no second DNS name. `canary-by-header` gives you a deterministic
switch (`X-Canary: always`) for testing before opening the percentage.

**Gateway API weights** (`httproute.yaml`) — `backendRefs` with `weight: 90 / 10`.
Cleaner, portable across controllers, and the standard direction; but it requires the
Gateway API CRDs and a controller that implements them.

| | nginx annotations | Gateway API |
|---|---|---|
| works on ingress-nginx today | yes | needs a Gateway-compatible controller |
| portable (Traefik, HAProxy, cloud) | no | yes |
| header/cookie/query matching | annotations (`canary-by-cookie`) | first-class `matches` |
| retries/timeouts | annotations | `HTTPRoute` + `BackendTLSPolicy` (in flux in 1.30) |

Both are in here because migrating is a project, not a flag.

## What to watch

| Symptom | Cause |
|---|---|
| 502 from the Ingress, pods Ready | the Service `targetPort` is wrong, or the readiness probe passes while the app listens on a different port |
| 504 on one endpoint only | `proxy-read-timeout` shorter than the app's slow path |
| 413 on upload | `proxy-body-size` (1 MB default) |
| canary gets 0% or 100% | two Ingresses without `canary: "true"` — nginx picks one and ignores the weight |
| sessions break on every deploy | `sessionAffinity: ClientIP` with a rolling update; move state out of the pod |
| external DB unreachable by name | `ExternalName` gives a CNAME, and the client resolves it with its own resolver (Golang's `netgo` and Alpine's musl both behave differently) |
