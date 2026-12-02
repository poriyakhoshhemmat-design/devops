# kubernetes

A self-hosted Kubernetes baseline, with **two ways to build the cluster** and one set of
manifests to populate it:

| Install path | Directory | Trade |
|---|---|---|
| hand-built kubeadm (read every line) | [`bootstrap/`](bootstrap) | 3 scripts you can debug; you own the upgrade plan |
| kubespray (maintained, offline) | [`kubespray/`](kubespray) | battle-tested install **and upgrade**, fetches every binary and image from our Nexus |

Both produce a cluster that [`production/`](production) and [`apps/`](apps) apply onto
unchanged — the manifests do not care which one created the API server.

Everything below is the kubeadm path plus the guard rails (RBAC, quotas, Pod Security,
NetworkPolicies) that stop it becoming a snowflake.

Not a managed-cloud wrapper. Every value here is something I have had to reason
about in production: audit policy, etcd quota, eviction thresholds, PDB vs drain
deadlocks, ACME staging before production.

```
           ┌──────────────── platform/ ────────────────┐
           │ namespaces (PSA labels) · RBAC · quotas   │
           └───────────────────┬───────────────────────┘
   bootstrap/                  │                   addons/
   kubeadm HA config ──> cluster ──> ingress-nginx, cert-manager,
   preflight (ansible)              metrics-server, kube-prometheus-stack
                                  │
                        apps/base ──> overlays/{staging,prod}
```

## What's inside

| Path | Contents |
|---|---|
| `bootstrap/kubeadm-config.yaml` | 3-node HA control plane, stacked etcd (8Gi quota, 1h compaction), API audit log, PSA admission plugin, ipvs kube-proxy |
| `bootstrap/01-init-control-plane.sh` | preflight (swap, modules, sysctls, containerd) + `kubeadm init --upload-certs`, prints join commands |
| `bootstrap/02-join-node.sh` | worker or control-plane join with cert key, same preflight |
| `bootstrap/preflight.yml` | the same checks as an Ansible play for a fleet (fails on unsynced clocks) |
| `addons/ingress-nginx` | 2 replicas, host network, TLS 1.2+, HSTS, Prometheus ServiceMonitor, topology spread |
| `addons/cert-manager` | HA webhook/cainjector, PDB, **staging issuer first**, prod issuer with HTTP-01 + DNS-01 |
| `addons/metrics-server` | 2 replicas, PDB — what HPA needs to exist |
| `addons/monitoring` | kube-prometheus-stack with retention, persistent TSDB, blackbox probe, etcd/controller/scheduler scrapes |
| `apps/base` | Deployment with probes + securityContext + topology spread, Service, Ingress, HPA v2 with scale-down stabilization, PDB, default-deny NetworkPolicy |
| `apps/overlays` | staging (1 replica, staging issuer) and prod (3 replicas, anti-affinity, prod issuer) |
| `platform/` | namespaces with PSA labels, developer Role + viewer ClusterRole, ResourceQuota + LimitRange |
| `production/` | the reference set: 9 directories of production manifests — workloads (Deployment/StatefulSet/DaemonSet/Job/CronJob), HA (spread, PDB, priority classes, HPA), routing (Service types, nginx canary, Gateway API), RBAC (workload + CI identities), NetworkPolicy (default-deny then allows), security (restricted PSA, hardened pod, ExternalSecret), storage (class, PVC, snapshots), SLO observability, autoscaling (HPA/VPA/KEDA). Each with a README explaining what breaks without it |
| `docs/runbooks/` | first responder, drain, upgrade, etcd disaster recovery |

## Bootstrap order

```bash
# 0. every node
sudo ./bootstrap/01-init-control-plane.sh        # cp1 only
sudo ./bootstrap/02-join-node.sh control-plane <token> <ca-hash> <cert-key>   # cp2, cp3
sudo ./bootstrap/02-join-node.sh worker <token> <ca-hash>

# 1. CNI (pod CIDR must match networking.podSubnet = 10.244.0.0/16)
kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml

# 2. guard rails before workloads
make platform

# 3. addons
make addons

# 4. workloads
make apply OVERLAY=staging
```

`bootstrap/01-init-control-plane.sh` is idempotent on the preflight half and
refuses to run `kubeadm init` on a node that already has `/etc/kubernetes/admin.conf`.

## Verify

```bash
make validate          # yaml syntax + kustomize render + kubeconform -strict
make diff OVERLAY=prod # server-side diff, no apply
```

`make validate` is the gate CI runs: rendered overlays are schema-checked against
Kubernetes 1.30 with `kubeconform -strict`, so a typo in `securityContext` or a
missing `selector` fails before it reaches a cluster.

## Security defaults, not options

- Pod Security Admission `restricted` on application namespaces, `baseline` on
  what needs it, `privileged` only for monitoring (node-exporter host access).
- Containers: `runAsNonRoot`, UID 65532, `readOnlyRootFilesystem`,
  `allowPrivilegeEscalation: false`, all capabilities dropped, `seccompProfile: RuntimeDefault`.
- `automountServiceAccountToken: false` on the workload SA.
- Default-deny NetworkPolicy, with explicit allows for ingress, Prometheus and DNS.
  The DNS egress rule is not optional: without it every lookup fails and looks
  like an application bug.
- API server: audit logging with 30-day retention, `NodeRestriction` +
  `PodSecurity` admission plugins, `Node,RBAC` authorization.
- Secrets never in git: `demo-api-db` is expected to come from an external
  secret operator or `kubectl create secret`. The RBAC file shows the pattern of
  granting read access by `resourceNames` only.

## Deliberate trade-offs

- **ipvs kube-proxy with `strictARP`** instead of kube-proxy-free Cilium: keeps
  the networking story simple; flip the CNI if you need eBPF.
- **`--kubelet-insecure-tls`** on metrics-server is there for kubeadm clusters
  with unapproved kubelet serving certs. Managed clusters should drop it.
- **`local-path` storage class** in the monitoring values: swap for your CSI.
  A single-node PV is not HA, and that is fine for metrics.

## Runbooks

| Runbook | Question it answers |
|---|---|
| `docs/runbooks/first-responder.md` | something is broken, where do I look first |
| `docs/runbooks/node-drain.md` | why is my drain hanging on a PDB |
| `docs/runbooks/cluster-upgrade.md` | the exact upgrade order, and why there is no rollback |
| `docs/runbooks/disaster-recovery.md` | etcd restore, practised quarterly |

## License

MIT
