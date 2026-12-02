# vault

**Chart:** `hashicorp/vault` 0.29.1 (Vault 1.18.2). **Why:** the root of the secret model
in this repo — External Secrets authenticates against it, and nothing else stores a
credential.

## What matters here

| Value | Why |
|---|---|
| `ha.replicas: 3` + `raft` | quorum 2. One replica is a pod, not HA |
| `dataStorage` PVC | Raft data on an emptyDir is a Vault that forgets everything on restart |
| `auditStorage` | audit logs on a volume survive a pod restart; stdout does not |
| `livenessProbe.enabled: false` | a sealed pod cannot answer a liveness check, and a restart does not unseal it |
| `podAntiAffinity` | leader + followers on one node is not HA whatever the replica count says |
| `disruptionBudget.maxUnavailable: 1` | a drain must not take the quorum below 2 |

## The operational truth about Vault

1. **Unseal is manual (Shamir).** Auto-unseal needs a cloud KMS/HSM. With Shamir, an
   unattended node reboot leaves a sealed pod that must be unsealed by a human with a
   key share. Decide that on purpose, write it in the runbook, and keep the shares in
   three different places (not three files on the same laptop).
2. **Initialisation happens once, ever.** `vault operator init` prints the root token and
   the unseal keys. Lose them and the data is gone; leak the root token and the data is
   gone. Revoke the root token after creating real auth methods.
3. **Vault is a dependency of your deploy pipeline now.** If External Secrets cannot read
   Vault, new pods cannot get credentials. That is a stronger coupling than most teams
   intend — accept it deliberately, or keep a break-glass path.

## Bring-up order (first install only)

```bash
kubectl -n vault exec -it vault-0 -- vault operator init      # once, save the output
kubectl -n vault exec -it vault-0 -- vault operator unseal    # x3, on each pod
kubectl -n vault exec -it vault-0 -- vault operator raft list-peers
kubectl -n vault exec -it vault-0 -- vault login <root>       # then create auth methods
```

## Verify

```bash
kubectl -n vault get pods             # 3/3 Running, not sealed
kubectl -n vault exec vault-0 -- vault status    # Sealed false, HA Mode active
kubectl -n vault exec vault-0 -- vault operator raft list-peers   # 3 voters
# the one that matters: can a workload actually read its secret
kubectl -n shop exec deploy/shop-api -- cat /vault/secrets/db   # rendered by the injector
```
