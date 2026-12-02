# cert-manager

**Chart:** `jetstack/cert-manager` v1.16.3. **Why:** without it every TLS secret is a
manual `openssl` invocation with an expiry date nobody tracks until the browser warning.

## What matters here

| Value | Why |
|---|---|
| `crd.enabled: true` | CRDs ship with the release; an out-of-band apply is a step someone forgets |
| `replicaCount: 2` + webhook/cainjector 2 | the webhook sits in the path of **every** Certificate and Issuer operation |
| `prometheus.servicemonitor` | certificate expiry is a metric; alert on it, not on the browser error |

## The issuer ordering (the actual production lesson)

```
ClusterIssuer letsencrypt-staging  ->  issue, verify, throw the cert away
ClusterIssuer letsencrypt-prod     ->  only after a staging certificate is Ready
```

A failed production challenge costs rate limit for **a week** (5 failures/hour, 5
duplicate certs/week). The issuers live in `kubernetes/addons/cert-manager/`, not in
this chart, because an issuer is cluster state a human reviews — see the two files
there.

## Upgrade notes

- CRD upgrades are **not** applied by `helm upgrade`. Read the release notes, then
  `kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/vX/cert-manager.crds.yaml`
  **before** bumping the chart.
- v1.15+ dropped some v1alpha2 fields. Any `Certificate` with `cert-manager.io/v1alpha2`
  fails admission after the upgrade — grep the manifests first.
- The webhook needs a CA bundle injected by cainjector. If cainjector is down, the webhook
  rejects everything with `x509: certificate signed by unknown authority`. That error
  means cainjector, not cert-manager itself.

## Verify

```bash
kubectl -n cert-manager get pods            # 2 each: controller, webhook, cainjector
kubectl get clusterissuer                   # READY True
kubectl get certificate -A                  # every one READY True, none False for >5 min
kubectl -n cert-manager logs deploy/cert-manager | grep -i 'error\|denied'
```
