# 04 — RBAC: least privilege that a team can actually operate

`platform/rbac/team-rbac.yaml` already has the human model (developer in one namespace,
on-call cluster reader). This directory adds the machine side: what a **workload** and a
**CI pipeline** are allowed to do.

## The four identities

| Identity | Kind | Accesses | Why it must exist |
|---|---|---|---|
| `shop-api` | ServiceAccount | read its own ConfigMap/Secret, nothing else | the API never calls the Kubernetes API; the SA exists so the pod is not `default` and has no token |
| `shop-api-deployer` | ServiceAccount | `get/list/watch/patch` Deployments, `delete` Jobs in `shop` | CI deploys without holding a human's kubeconfig |
| `node-log-shipper` | ServiceAccount | `get/list/watch` Pods (for enrichment) | a DaemonSet that reads the pod list |
| `kube-prometheus` | ServiceAccount | cluster-wide read | built into kube-prometheus-stack; do not reinvent it |

## The rules that prevent the usual RBAC mess

| Rule | Because |
|---|---|
| `automountServiceAccountToken: false` on the pod | a token mounted "just in case" is a credential available to every RCE |
| one Role per namespace, one ServiceAccount per workload | `default` shared by five apps means one compromised app is all five |
| never `verbs: ["*"]` or `resources: ["*"]` | it inherits every future resource, including ones with more power |
| `resourceNames` where a single object is meant | "read the `shop-api-config` ConfigMap" is a different grant from "read all ConfigMaps" |
| no `secrets` verb in a workload Role | apps get their secret through a mounted file or env, not the API |
| `aggregationRule` for cluster-wide readers | compose the on-call reader from labelled rules instead of maintaining a 200-line ClusterRole |
| bindings to **Groups** from the IdP, not users | a person leaving is an IdP change, not a kubectl edit |

## What `kubectl auth can-i` should answer

Run these after applying — they are the acceptance tests for this directory:

```bash
# the workload's own account cannot read secrets through the API
kubectl auth can-i get secrets --as=system:serviceaccount:shop:shop-api -n shop     # no

# the deployer can patch a deployment but not touch RBAC or nodes
kubectl auth can-i patch deployments --as=system:serviceaccount:shop:shop-api-deployer -n shop   # yes
kubectl auth can-i create rolebindings --as=system:serviceaccount:shop:shop-api-deployer -n shop # no
kubectl auth can-i delete nodes --as=system:serviceaccount:shop:shop-api-deployer               # no

# on-call can read, not write
kubectl auth can-i list pods --as=oidc:team-oncall -A                                          # yes
kubectl auth can-i delete pods --as=oidc:team-oncall -n shop                                   # no
```

A Role that grants more than the test above allows is a bug, not a convenience.

## The escalation paths to close

| Path | How it works | Closed by |
|---|---|---|
| create a pod that mounts a more privileged SA | `pods/create` + `serviceaccounts/use` | do not grant `pods/create` outside a namespace the team owns; restrict SA use with `resourceNames` |
| `escalate`/`bind` on roles | grant yourself a ClusterRole | never grant `escalate`, `bind`, or write access to `roles`/`clusterroles` |
| read a secret, then use its cloud credential | `secrets/get` | workloads never read Secrets via the API |
| exec into a pod with a privileged SA | `pods/exec` | not in any default role; a separate `debugger` role bound per incident (see `platform/rbac`) |
| create a `ValidatingWebhookConfiguration` | intercept and mutate everything | only platform admins get `admissionregistration.k8s.io` |
| `impersonate` a user | become anyone | no `impersonate` outside the platform team |
| a CI token in a repo secret | full cluster access from a laptop | short-lived, namespace-scoped SA token, rotated per pipeline |

## Token hygiene

Kubernetes 1.24+ no longer auto-creates long-lived ServiceAccount token Secrets. If a
pipeline needs a kubeconfig, mint a **bound, short-lived** token:

```bash
kubectl create token shop-api-deployer -n shop --duration=1h
```

That token is bound to the SA, expires, and appears in the audit log as that SA. A
`Secret` of type `kubernetes.io/service-account-token` never expires and is the thing
people paste into a CI variable and forget for two years.
