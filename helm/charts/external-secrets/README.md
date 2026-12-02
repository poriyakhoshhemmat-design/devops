# external-secrets

**Chart:** `external-secrets/external-secrets` 0.12.1. **Why:** it is the only way a
secret reaches a pod without being base64 in git, copied into a CI variable, or typed
into `kubectl create secret` by a human.

## How it fits

```
Vault  ──(Kubernetes auth, per-namespace role)──▶  ESO controller
                                                     │ creates / refreshes
                                                     ▼
                                          Secret (ordinary, in-cluster)
                                                     │
                                            mounted / envFrom
```

The app never talks to Vault. It reads a normal Secret, which means **no application
code changes** to adopt it — and that is what makes it deployable.

## What matters here

| Value | Why |
|---|---|
| `replicaCount: 2` + `leaderElect` | one leader does the syncing; the second is for when the first's node goes |
| `webhook.certManager.enabled` | the validating webhook is how a typo'd `remoteRef` fails at apply time instead of retrying forever |
| `serviceMonitor` | `externalsecret_sync_calls_error` rising is an auth failure, hours before the app notices |
| ClusterRole, not cluster-admin | ESO writes Secrets; it must not read them back |

## The three failure modes

1. **Rotation without a restart.** Most apps read the env var once. ESO refreshes the
   Secret hourly; the pod keeps the old value until it restarts. Fix per-app (reload on
   file change) or with a rollout trigger — not by lowering `refreshInterval`.
2. **Vault auth expiry.** ESO authenticates as a ServiceAccount; if the Vault role's
   bound service account name or namespace is wrong, every sync fails while the previous
   Secret value keeps working — so it looks fine until a rotation.
3. **Deleted target Secret.** `creationPolicy: Owner` deletes the Secret when the
   ExternalSecret is deleted. That is correct for GitOps and surprising on `helm
   uninstall`.

## Verify

```bash
kubectl get clustersecretstore                # STATUS Valid
kubectl get externalsecret -A                 # every one STATUS SecretSynced
kubectl -n shop get secret shop-api-db -o jsonpath='{.metadata.annotations}'  # refresh time
# force a refresh and watch it succeed rather than assume
kubectl -n shop annotate externalsecret shop-api-db force-sync="$(date +%s)" --overwrite
```
