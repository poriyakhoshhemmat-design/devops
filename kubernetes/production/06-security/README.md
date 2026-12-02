# 06 — security: Pod Security, hardened pods, secrets that are not in git

Three separate problems that get bundled: **what a pod is allowed to be** (admission),
**what the process inside is allowed to do** (securityContext), and **how the secret got
there** (external secret stores).

## Pod Security Admission: the only free admission control you should be using

Kubernetes ships PSA. Three levels, applied per namespace with two labels:

| Level | Enforces | Breaks |
|---|---|---|
| `privileged` | nothing | — |
| `baseline` | no hostNetwork/hostPID/hostIPC, no privileged containers, no added capabilities beyond a safe list, seccomp not unconfined | anything that needs `NET_ADMIN` (VPN sidecars, some CNI agents — those run in `kube-system`, which is exempt) |
| `restricted` | baseline + non-root, no privilege escalation, seccomp `RuntimeDefault`, all capabilities dropped, restricted volume types | hostPath mounts (log shippers), `runAsUser: 0` images |

```yaml
labels:
  pod-security.kubernetes.io/enforce: restricted
  pod-security.kubernetes.io/enforce-version: latest    # pin to v1.30 in a managed cluster
  pod-security.kubernetes.io/audit: restricted
  pod-security.kubernetes.io/warn: restricted
```

`warn` is what makes adoption possible: it prints the violation on `kubectl apply`
without rejecting, so a team can see what would break *before* `enforce` flips.

Two things worth knowing: PSA does **not** validate existing pods (it is admission
only), and a DaemonSet that needs `hostPath` must live in a namespace with `baseline` —
not in `shop` with `restricted`. This repo does exactly that in `01-workloads`: the log
shipper is in `shop` for the example, and the README for it says plainly that a real
deployment moves it to a `kube-system`-like namespace with `baseline`.

## securityContext: the fields that actually stop things

| Field | Effect | Consequence |
|---|---|---|
| `runAsNonRoot: true` | admission rejects an image whose USER is root | an image with no USER fails to start — that is the point |
| `readOnlyRootFilesystem: true` | no writes except mounted volumes | the app must write to `emptyDir`/`/tmp`, which is why that volume exists in every manifest here |
| `allowPrivilegeEscalation: false` | no setuid/setgid, blocks `sudo` inside the container | some entrypoints (`gosu`, `su-exec`) fail; use `USER` instead |
| `capabilities.drop: ["ALL"]` | no NET_RAW, no CAP_SYS_ADMIN | `ping` fails in the container (raw sockets); use an exec probe, not `ping` |
| `seccompProfile: RuntimeDefault` | ~50 syscalls blocked | almost nothing breaks; the exceptions are old Java/Node on unusual kernels |
| `fsGroup` | file ownership on mounted volumes | without it a non-root app cannot write to a PVC |

`readOnlyRootFilesystem` plus a non-root user is the combination that stops most
container escapes from being useful. Both are in every workload manifest here, and both
force a `/tmp` emptyDir — which is why they appear together.

## Secrets: three legitimate ways, none of them a YAML file

| Approach | How | Use when |
|---|---|---|
| **External Secrets Operator** | an `ExternalSecret` CRD pulls from Vault/AWS SM/Silo, materialises a normal Secret | the default for anything real: rotation happens in the store |
| **Sealed Secrets** | the ciphertext is committed, the controller decrypts | GitOps without an external store; you cannot rotate without re-sealing |
| **CSI secret store driver** | secrets mounted from a provider volume, never stored as a Secret object | you want no Secret objects at all (best, most moving parts) |

What is **not** legitimate: a `Secret` in git with base64 values. Base64 is not
encryption, and `kubectl get secret -o jsonpath` is one command.

The `ExternalSecret` in this directory is a CRD — validated here only for shape. With
ESO installed it is a real, rotating secret. Without it, `kubectl apply` fails with
"no matches for kind", which is a better error than a plaintext password in git.

## Supply chain (the part PSA does not do)

| Control | Tool | Where |
|---|---|---|
| scan the image before deploy | Trivy in `devsecops/sast/trivy` | CI, blocking |
| sign the image | cosign (keyless) | CI, after build |
| verify the signature at admission | Sigstore Policy Controller / Kyverno | cluster |
| pin by digest, not tag | `image@sha256:...` | manifests (a tag is mutable) |
| forbid `:latest` | Kyverno / OPA policy | cluster |

This repo stops at the CI half (scanning) and documents the admission half, because the
policy controller is a cluster-wide decision with its own upgrade path.

## Checklist

- [ ] namespace labelled `restricted` (enforce + audit)
- [ ] every pod: non-root, no privilege escalation, readOnlyRootFilesystem, drop ALL
- [ ] `/tmp` emptyDir where the app needs to write
- [ ] no `secrets/get` in any workload Role
- [ ] secrets from ESO/CSI, rotation proven once
- [ ] images pinned by digest, scanned in CI, signed
- [ ] no `hostPath` outside the namespaces that legitimately need it
- [ ] `kubectl auth can-i` tests from `04-rbac` pass
