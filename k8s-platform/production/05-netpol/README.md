# 05 — NetworkPolicy: default-deny, then earn every allow

A cluster with no NetworkPolicy is a flat network: any pod can reach any pod, including
the database, the metadata endpoint and every other tenant's service. The fix is not
"add some policies" — it is **deny first**, then add the smallest allow that makes the
service work.

```
default-deny-all (ingress + egress, both protocols)
   ├── allow-ingress-from-controller   : ingress-nginx / gateway → app pods, :8080
   ├── allow-dns-egress                : every pod → kube-dns, :53 (UDP+TCP)
   ├── allow-app-to-db                 : app pods → db pods, :5432
   ├── allow-scrape                    : monitoring → app pods, :8080
   └── allow-egress-to-internet        : explicit egress CIDR or proxy, if needed
```

## The five facts that make this tractable

1. **Policies are additive.** Two policies that select the same pod are OR'd. There is
   no "deny specific" in the middle — isolation comes from a default-deny you widen.
2. **A policy selects pods, not namespaces.** `podSelector` picks the *target*; the
   namespace appears inside `from`/`to` as a `namespaceSelector`.
3. **Empty `podSelector: {}` means "all pods in this namespace"**, and an empty
   `ingress: []` means "deny all ingress". `ingress: [{}]` means "allow from anywhere",
   which is the opposite. That one-character difference is the most common mistake.
4. **Egress needs DNS.** Deny egress and every service breaks with `no such host` — not
   a network error, a resolver error, so the obvious troubleshooting is wrong.
5. **The CNI must enforce it.** Calico, Cilium, Antrea do. Flannel (plain) does not: the
   policy applies and does nothing, which is worse than none because it looks covered.

## What each policy in `netpol.yaml` is for

| Policy | Selects | Allows | Without it |
|---|---|---|---|
| `default-deny-all` | all pods in `shop` | nothing | flat network; any compromised pod reaches the DB |
| `allow-ingress-nginx` | `shop-api` | :8080 from `ingress-nginx` namespace | 502s, and the temptation to delete the policies |
| `allow-dns-egress` | all pods | :53 to `kube-system` | every outbound name fails |
| `allow-app-to-db` | `shop-db-client` | :5432 to `shop-db` | the app cannot reach its database |
| `allow-metrics-scrape` | all pods | :8080 from `monitoring` | `up == 0` for every target, and a pager that fires on a policy change |
| `allow-egress-external` | `shop-api` | :443 to the internet, via the egress gateway | outbound API calls fail (or you open 0.0.0.0/0 and lose the point) |

## Egress: the half everyone forgets

Ingress policies are the popular half. Egress is where an incident actually spreads: a
compromised pod with unrestricted egress can upload your database to anywhere. Two
shapes, pick one:

| Shape | How | Trade-off |
|---|---|---|
| allow-by-CIDR | `to: ipBlock: cidr: 203.0.113.0/24` | breaks the first time a vendor changes IPs |
| allow-by-namespace | a cluster egress gateway (Cilium, Istio, or a squid Deployment) | one hop more; the gateway becomes critical infrastructure |

`allow-egress-external` uses an `ipBlock` **with `except`** for the cluster range, so a
pod cannot reach the node network or the cloud metadata endpoint (`169.254.169.254`)
through the same rule. That `except` is the difference between a policy and a formality.

## Verification (there is no validator for intent)

```bash
# which policies select this pod?
kubectl get netpol -n shop -o json | jq -r '.items[] | select(.spec.podSelector.matchLabels["app.kubernetes.io/name"]=="shop-api") | .metadata.name'

# actually test it: from a throwaway pod, attempt a connection that should be denied
kubectl -n shop run nettest --rm -it --image=nicolaka/netshoot --restart=Never -- \
  nc -zv -w2 shop-db 5432          # expected: timeout / refused
kubectl -n shop run nettest --rm -it --image=nicolaka/netshoot --restart=Never -- \
  nslookup kubernetes.default      # expected: resolves (DNS allow works)
```

The `nc` test is the only proof. A policy that "looks right" and a CNI that ignores it
produce the same `kubectl get netpol` output.
