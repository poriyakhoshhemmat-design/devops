# 03 — GKE: Autopilot vs Standard, Workload Identity, and the release channel trap

## Autopilot or Standard

| | Autopilot | Standard |
|---|---|---|
| you manage | workloads (pods, Services, PVCs) | nodes, node pools, autoscaling, node OS |
| billing | per **pod** (vCPU/memory requested), minimum per pod | per **node** (the VM, whether busy or not) |
| scale to zero | yes, per pod | no — the node stays |
| privileged pods | heavily restricted (no `hostPath`, no hostNetwork on most) | allowed |
| DaemonSets | only a curated set | any |
| price for a bursty dev cluster | lower (no idle nodes) | higher |
| price for a dense, steady cluster | **higher** (per-pod overhead) | lower |

The decision is usually made by one line: **does anything need host-level access?** A CNI that
runs as a DaemonSet with `hostNetwork`, a node-exporter, an NFS client, a GPU operator — each
pushes you to Standard. Everything else is Autopilot and a much smaller operational surface.

## Workload Identity: one annotation, and what it replaces

```yaml
# the Kubernetes side
apiVersion: v1
kind: ServiceAccount
metadata:
  name: shop-api
  namespace: shop
  annotations:
    iam.gke.io/gcp-service-account: shop-api@prj-prod-app.iam.gserviceaccount.com
```

```bash
# the IAM side: who may impersonate that SA
gcloud iam service-accounts add-iam-policy-binding shop-api@prj-prod-app.iam.gserviceaccount.com \
  --role=roles/iam.workloadIdentityUser \
  --member="serviceAccount:prj-prod-app.svc.id.goog[shop/shop-api]"
```

What this removes: the node service account. Without Workload Identity, every pod on a node
inherits the node SA — so one compromised pod can read every bucket the node can, and the audit
log says "the node did it". With it, each pod has its own identity and Cloud Audit Logs name
the workload.

The string `PROJECT.svc.id.goog[namespace/serviceaccount]` is the whole contract; a typo in
either half gives `Permission iam.serviceAccounts.getAccessToken denied` with no hint.

## Release channels: the decision nobody revisits

| Channel | Upgrade cadence | Suitable for |
|---|---|---|
| Rapid | weekly-ish, newest minor first | a cluster you use to test your own upgrade process |
| Regular (default) | ~2–3 months after Rapid | most production |
| Stable | ~2–3 months after Regular, most-tested | regulated/critical, slow-moving |
| Extended | +6–12 months of support per version | not on a supported minor in time, or an appliance |

`No channel` (the legacy option) means **manual** upgrades and no automatic security patches
for the control plane — it is the setting that produces a 1.24 cluster in 2026.

Two more settings that decide whether upgrades hurt:

- **maintenance window** — a 4-hour window per week, and **not** during your deploy window.
  Without one, GKE picks the time and it will be 02:00 on a Saturday in the release week.
- **maintenance exclusions** — "no upgrades between 20 Dec and 5 Jan". Use for a code freeze,
  and remember it also *defers security patches*, which is a trade, not a free win.

## Node auto-provisioning and the pod that cannot schedule

Autopilot provisions nodes for you. On Standard, `cluster_autoscaler` or **NAP** does it. The
failure mode is identical and looks like a capacity problem:

```
0/6 nodes are available: 6 Insufficient cpu.
```

but the real cause is usually one of:

| Cause | Check |
|---|---|
| the pod requests more than the largest allowed node | `--max-node-cpu` / the node pool's machine type |
| node pool at `maxSize` | `gcloud container node-pools describe` |
| **pod CIDR exhausted** | the secondary range is the hard limit; `/16` ≈ 65k pods, a `/22` is 1k |
| taint with no toleration | `kubectl describe node` → Taints |
| ephemeral storage limit | `ephemeral-storage` requests are a common blocker on image-heavy pods |

## Binary Authorization: deploy-time admission

```yaml
# a policy, applied to the cluster: only images attested by this attestor may run
admissionWhitelistPatterns:
  - namePattern: gcr.io/gke-release/*
defaultAdmissionRule:
  evaluationMode: REQUIRE_ATTESTATION
  enforcementMode: ENFORCED_BLOCK_AND_AUDIT_LOG
  requireAttestationsBy:
    - projects/prj-prod-app/attestors/build-pipeline
```

It is the GCP counterpart of Kyverno's `verifyImages`, and it has the same shape: an attestor,
a signature created by the pipeline after a successful scan, and a cluster that refuses
anything unsigned. The operational cost is real — the pipeline becomes a hard dependency of
deployment, and an attestor's public key rotation is now an outage risk.

## Cluster design that survives a zone loss

| Setting | Value | Why |
|---|---|---|
| `location` | a **region**, not a zone | a zonal cluster is a single point of failure; regional gives 3 control planes and nodes in 3 zones |
| node locations | ≥ 2 zones | else all nodes land in one |
| `master_authorized_networks` | your VPN/bastion CIDR only | a public control plane endpoint with `0.0.0.0/0` is an exposed admin API |
| `private_cluster_config.enable_private_nodes` | true | nodes get no external IP; egress via Cloud NAT |
| `enable_shielded_nodes` | true | secure boot + integrity monitoring, free |
| `binary_authorization` | evaluate and audit first | enforce after the pipeline signs everything |
| `logging_config` | all components, but ship to a project-level sink | GKE's own log storage is billed and capped |
| `resource_usage_export` | enabled | per-namespace cost, which is the only way to attribute a shared cluster |

## Upgrade order

```
control plane (channel-driven) → node pools (surge upgrade) → deprecations
        ↑ GKE upgrades the CP for you      ↑ you choose the strategy and the window
```

- **Surge upgrade** (`max_surge`, `max_unavailable`) is the node strategy: `max_surge=1` means
  an extra node appears, the new one joins, the old one drains. `max_unavailable>0` is faster
  and can dip capacity — do not use it for a pool without headroom.
- **Deprecated APIs** are the silent killer: a cluster upgrade removes an API, and a manifest
  with `autoscaling/v2beta2` stops being reconcilable. GKE reports these under
  `Deprecation Insights`; read them before the window, not after.
