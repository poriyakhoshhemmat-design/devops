# policy — the gate that a CI pipeline cannot provide

Every other control in this section runs *before* a deploy. This one runs **at
admission**, on the API server, and it is the only place where "we only run signed
images" is a fact instead of an intention.

```
CI: build ──▶ scan ──▶ SBOM ──▶ sign ──┐
                                       │  (registry)
   kubectl apply ──▶ Kyverno webhook ──┴──▶ verify signature + digest ──▶ admit / reject
```

## Why Kyverno (and not OPA Gatekeeper) here

| | Kyverno | OPA Gatekeeper |
|---|---|---|
| policy language | YAML, Kubernetes-native | Rego |
| signature verification | built in (`verifyImages`) | needs an external attestor |
| mutation (defaults, image rewrite) | built in | separate mutator, or none |
| fit for this repo | policies are readable without learning a language | better if the org already speaks Rego |

Both are fine. The choice here is "a reviewer can read the rule and see the intent",
which matters more than expressiveness for the handful of policies below.

## The policies in `kyverno-policies.yaml`

| Policy | Enforces | Replaces |
|---|---|---|
| `require-image-digest` | `image: repo@sha256:...` | a mutable tag — "the image changed under us" |
| `disallow-latest-tag` | no `:latest`, no untagged image | `imagePullPolicy: Always` masquerading as a version |
| `restrict-image-registries` | only the org's registries | a pod from Docker Hub that nobody scanned |
| `require-resource-requests-limits` | requests + limits set | a pod that evicts its neighbours |
| `require-probes` | readiness + liveness | traffic to a pod that cannot serve |
| `disallow-privileged-and-hostpath` | no privileged, no hostPath outside allowlist | a container that owns the node |
| `verify-image-signatures` | cosign keyless signature from this CI identity | the unsigned image that passed every other gate |

`verify-image-signatures` is the one that makes the supply chain real. Its
`subject`/`issuer` pair is the whole trust model: **who built it** (this GitLab project's
OIDC identity) and **who vouched for that identity** (GitLab's OIDC issuer). Without
both, "signed" means "signed by anyone with a cosign binary".

## Rollout order (do not start at `Enforce`)

| Step | `validationFailureAction` | Effect |
|---|---|---|
| 1 | `Audit` | every violation is a `PolicyReport`, nothing is blocked |
| 2 | `Audit` + a dashboard/alert on the reports | you learn what the fleet actually does |
| 3 | `Enforce` for the cheapest rules (latest tag, privileged) | immediate wins, no real workload breaks |
| 4 | `Enforce` for digest + resources + probes | after the reports are clean |
| 5 | `Enforce` for signatures | last: it needs the signing pipeline to be reliable first |

`PolicyException` is the escape hatch — namespace-scoped, with an expiry discipline:

```yaml
apiVersion: kyverno.io/v2
kind: PolicyException
metadata:
  name: allow-latest-in-dev
  namespace: dev
spec:
  exceptions:
    - policyName: disallow-latest-tag
      ruleNames: ["no-latest-tag"]
  match:
    any:
      - resources:
          namespaces: ["dev"]
```

An exception in `prod` is a policy change; an exception in `dev` is a lab. Keep them
separate or the exceptions become the policy.

## Verifying the loop end to end

```bash
# 1. the image is signed, and by whom
cosign verify ghcr.io/example/shop-api@sha256:... \
  --certificate-identity-regexp 'https://gitlab.com/poriyakhoshhemmat-design/.*' \
  --certificate-oidc-issuer https://gitlab.com

# 2. the policy sees the same thing (dry-run, no cluster change)
kubectl apply --dry-run=server -f deployment.yaml     # rejected = the policy works

# 3. the exceptions currently in force
kubectl get policyexceptions -A

# 4. what would have been blocked, before you enforce it
kubectl get policyreport -A | grep -v 'pass'
```

## Where this fails in practice

| Symptom | Cause |
|---|---|
| everything is rejected at once | `Enforce` from day one; use `Audit` first |
| a legitimate image is rejected as unsigned | keyless verification needs the *certificate identity*, not a public key — a wrong regexp looks identical to an unsigned image |
| the webhook times out and blocks all deploys | `failurePolicy: Fail` with the controller down; keep a second replica and a `matchConditions` scope |
| policies pass locally, fail in prod | different registries; the allowlist is per-cluster |
| the report is empty | Kyverno is not running, or `background: true` is off and audit cannot scan existing pods |
