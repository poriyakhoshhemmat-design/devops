# 03 — EKS: the five things that are different from a cluster you built

EKS removes the control plane — patching, etcd, the API server certificate rotation. It does
not remove Kubernetes, and it adds four mechanisms that only exist here. Everything below is
a failure mode that a self-managed cluster does not have.

## 1. The VPC CNI runs out of IP addresses

Every pod gets a **VPC IP**, from the node's ENI, from the subnet CIDR. Not an overlay. The
node's ENI limit decides how many pods fit, and the subnet's /24 decides how many nodes fit.

| Instance type | ENIs | IPv4 per ENI | Max pods (approx) |
|---|---|---|---|
| t3.medium | 3 | 6 | 17 |
| m6i.large | 3 | 10 | 29 |
| m6i.4xlarge | 8 | 30 | 234 |

A /24 subnet has 251 usable IPs. With `m6i.large` at 29 pods per node, that is **8 nodes** —
and the CNI pre-allocates warm IPs, so the practical number is lower. The failure looks like:

```
0/12 nodes are available: 12 Insufficient pods
```
or a pod stuck in `ContainerCreating` with `failed to assign an IP address to container`.

Fixes, in order of how much they cost:

1. **Bigger subnets** (/22 instead of /24) — free if you planned ahead, a rebuild if not.
2. **Prefix delegation** (`ENABLE_PREFIX_DELEGATION=true`) — each ENI gets /28 prefixes, so
   pods are addressed in blocks: ~16× the pod density from the same ENI. Requires a
   compatible instance type and NIC.
3. **Secondary CIDR + custom networking** — pods in a different CIDR via `ENIConfig`, nodes
   in the small one. The usual rescue for a cluster that is already built.
4. **CNI in overlay mode** (Cilium/Calico) — gives up the "pods are VPC-native" property that
   made you choose EKS.

## 2. Pod Identity vs IRSA: pick one, and know why

| | IRSA (OIDC) | EKS Pod Identity (2023+) |
|---|---|---|
| how | service account annotated with a role ARN; the OIDC provider in the cluster trusts it | agent on each node; the pod gets credentials from the node's identity |
| trust policy | must trust the cluster's OIDC provider, with a `sub` condition per namespace+SA | trusts `pods.eks.amazonaws.com`, with `kubernetes-service-account`/`namespace` conditions |
| cross-cluster reuse | a role per cluster (the provider ARN differs) | the same role across clusters |
| session tags | limited | propagated, so CloudTrail shows the pod |
| when it breaks | OIDC provider thumbprint drift; a role bound to a deleted SA | agent not installed on the node group; older node AMIs |

The practical rule: **Pod Identity on new clusters, IRSA where it already exists** — but never
both for the same service account, and never a node role that also carries workload
permissions. A node role with `s3:*` gives every pod on that node the same access, which
defeats the entire point of per-pod identity.

## 3. The upgrade order is imposed by version skew

EKS supports one minor version at a time, and components have skew limits:

```
control plane (1.31)  →  node groups + Karpenter (1.30–1.31)  →  add-ons  →  kube-proxy
                        ↑ kubelet may be one minor behind      ↑ each add-on has its own
                                                                compatibility matrix
```

The order that works:

1. `aws eks update-cluster-version` — the control plane. **Irreversible**: you cannot roll it
   back. Do it in a maintenance window.
2. Node groups to the same minor (`create-nodegroup` version bump, or Karpenter's
   `NodePool` + drift). During this window the API server is newer than the kubelets, which
   is the supported direction.
3. Managed add-ons: VPC CNI, CoreDNS, kube-proxy, EBS CSI. The CNI must be compatible with
   the control plane's minor, and upgrading it last is how you get pods that cannot get IPs.
4. Your own controllers (ALB controller, external-dns, cert-manager) — check each against the
   new API versions. `kubectl get --raw /metrics | grep apiserver_requested_deprecated_apis`
   before the upgrade is the cheapest warning you will get.

Doing 2 before 1 leaves kubelets **newer** than the API server, which is unsupported and
shows up as nodes that register and immediately go NotReady.

## 4. What the control plane logs do not tell you

Enable all five log types (`api`, `audit`, `authenticator`, `controllerManager`, `scheduler`)
or the first incident is unanswerable. But note:

- `authenticator` is where IAM→RBAC mapping failures appear (`AccessDenied` from a pod using
  IRSA looks like a Kubernetes RBAC error, not an IAM one).
- The **audit log in CloudWatch is per-cluster and costs ~$0.50/GB ingested**. A busy
  cluster generates tens of GB/month. Ship it to S3 with a lifecycle rule instead, or accept
  the line item deliberately.

## 5. The things you still own

| You own | Because |
|---|---|
| node AMIs and their patching | managed node groups patch the AMI *you* specify; the default is not "always latest" |
| the CNI, CoreDNS, kube-proxy versions | they are add-ons you upgrade, not part of the control plane |
| storage (EBS CSI driver, StorageClasses) | the driver is an add-on; the SCs and their `reclaimPolicy` are yours |
| ingress, cert-manager, policy | EKS has no opinion |
| the cluster's IAM | the cluster role, node role, and every workload role |
| cost | the control plane is ~$0.10/hour (~$73/month) **per cluster**, before nodes |

That last row is why "one cluster per environment" beats "one cluster per team" until the
isolation requirement justifies the price.

## The minimum viable production cluster, as values

| Setting | Value | Why |
|---|---|---|
| `endpoint_public_access` | `false` | with it on, the API server is reachable from the internet; with it off you need a VPN/bastion, which you should have anyway |
| `endpoint_private_access` | `true` | |
| `cluster_log_types` | all five | an incident without audit logs is a guess |
| `enabled_cluster_log_types` + S3 export | on | CloudWatch retention is 30 days by default; S3 is permanent and cheaper |
| node groups | ≥ 2 AZs, `desired < max` | the autoscaler needs headroom to place a pod while a node drains |
| `bootstrap_self_managed_addons` | `false` | otherwise EKS installs a CNI version you did not choose |
| OIDC provider | created | required for IRSA |
| EKS Pod Identity agent | installed | required for Pod Identity |
| KMS envelope encryption for Secrets | on (create-time only) | turning it on later requires re-creating every Secret |

The last one is the classic regret: `encryption_config` can only be set at cluster creation.
A cluster without it has Secrets as plaintext in etcd, and there is no retrofit.
