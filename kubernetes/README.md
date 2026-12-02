# kubernetes

A self-hosted Kubernetes baseline with **three parts**: two ways to build the cluster, and
one library of manifests to populate it.

| Part | Directory | What it is |
|---|---|---|
| the cluster, explained | [`kubeadm/`](kubeadm) | 9 scripts + 10 documents: what `init` and `join` actually do, HA/VIP, etcd, certificates, upgrade, offline images, troubleshooting |
| the cluster, maintained | [`kubespray/`](kubespray) | pinned v2.26.0 / k8s v1.31.4, production inventory, install **and** upgrade playbooks, **fully offline** — every binary from a Nexus raw repo, every image through five Nexus docker proxies |
| the workloads | [`manifests/`](manifests) | 9 directories of reference objects: workloads, HA, routing+canary, RBAC, NetworkPolicy, hardened security, storage+snapshots, SLO rules, autoscaling |

`apps/` is a demo workload wired through `kustomize` overlays; `platform/` is namespaces,
RBAC and quotas; `addons/` is ingress-nginx, cert-manager, metrics-server and the
Prometheus stack. Both install paths produce a cluster that everything applies onto
unchanged — a manifest does not know which one created the API server.

```
        ┌──────────────── platform/ ────────────────┐
        │ namespaces (PSA labels) · RBAC · quotas    │
        └───────────────────┬───────────────────────┘

 kubeadm/  (read every line)          kubespray/  (maintained, offline)
   init, join, certs, etcd,             inventory + playbooks, upgrades,
   upgrade, troubleshooting              everything from Nexus
        └───────────────┬───────────────┘
                        ▼
                    the cluster ──► addons/ (ingress, cert-manager, metrics, Prometheus)
                        │
                        ├──► manifests/  the 9 reference sets
                        └──► apps/base ──► overlays/{staging,prod}
```

Not a managed-cloud wrapper. Every value here is something I have had to reason about:
audit policy, etcd quota, eviction thresholds, PDB-vs-drain deadlocks, ACME staging before
production.

## Why both kubeadm and kubespray

kubespray is the one to run: it encodes the tedious and easy-to-get-wrong parts (etcd
membership, certificates, the offline image contract) and it has an upgrade path.

`kubeadm/` exists because **every kubespray failure is one of kubeadm's mechanisms** — a
bootstrap token, a CA hash, an etcd quorum, a static pod. A team that only knows
`ansible-playbook cluster.yml` cannot tell a bad token from a bad network, and this
directory is where those mechanisms are written down with the commands that distinguish
them. It is also the escape hatch when kubespray's assumptions (supported distro, a
particular CNI, three clean hosts) do not hold.

Neither is a toy: `kubeadm/config/init-config.yaml` is a v1beta4 config with audit logging,
an 8 GiB etcd quota, an explicit certSAN list for the VIP, and a kubelet that reserves
capacity — and it is parsed by the real `kubeadm` binary in CI, not by a YAML linter.

## What's inside

| Path | Contents |
|---|---|
| `kubeadm/config/init-config.yaml` | `InitConfiguration` + `ClusterConfiguration` + `KubeletConfiguration` in one file, **validated by the real kubeadm binary** |
| `kubeadm/config/join-*.yaml` | control plane and worker join configs (token, CA hash, `--certificate-key`) |
| `kubeadm/config/audit-policy.yaml` | Metadata for Secrets (never the body), RequestResponse for RBAC changes, Request for workload mutations |
| `kubeadm/config/containerd.toml` | `SystemdCgroup = true` + every registry mirrored to Nexus |
| `kubeadm/scripts/` | preflight, init, both joins, certificates, etcd snapshot + restore, upgrade, `verify-cluster.sh` (12 checks) |
| `kubeadm/docs/` | how kubeadm works, preflight, init, HA, etcd, workers, certificates, upgrade, offline, troubleshooting |
| `kubespray/inventory/prod/` | 3 control planes (stacked etcd) + 3 workers, kube-vip VIP `10.10.10.10`, calico, IPVS |
| `kubespray/inventory/prod/group_vars/all/offline.yml` | every `*_download_url` → Nexus raw, every `*_image_repo` → Nexus docker proxy |
| `addons/ingress-nginx` | 2 replicas, host network, TLS 1.2+, HSTS, Prometheus ServiceMonitor, topology spread |
| `addons/cert-manager` | HA webhook/cainjector, PDB, **staging issuer first**, prod issuer with HTTP-01 + DNS-01 |
| `addons/metrics-server` | 2 replicas, PDB — what HPA needs to exist |
| `addons/monitoring` | kube-prometheus-stack with retention, persistent TSDB, blackbox probe, etcd/controller/scheduler scrapes |
| `apps/base` | Deployment with probes + securityContext + topology spread, Service, Ingress, HPA v2 with scale-down stabilization, PDB, default-deny NetworkPolicy |
| `apps/overlays` | staging (1 replica, staging issuer) and prod (3 replicas, anti-affinity, prod issuer) |
| `platform/` | namespaces with PSA labels, developer Role + viewer ClusterRole, ResourceQuota + LimitRange |
| `manifests/` | the reference library: 9 standalone kustomizations, each with a README saying what breaks without it |
| `docs/runbooks/` | first responder, drain, upgrade, etcd disaster recovery |

## Build it

```bash
# --- kubeadm path (kubeadm/README.md explains each of these) ---
cd kubeadm
sudo ./scripts/00-preflight.sh --check-only      # audit this host; --install adds packages
sudo ./scripts/01-init-control-plane.sh          # cp1: validate config, init, CNI, join cmds
sudo ./scripts/02-join-control-plane.sh --certificate-key <key> --advertise 10.10.10.12
sudo ./scripts/03-join-worker.sh --node-ip 10.10.10.21
./scripts/verify-cluster.sh

# --- kubespray path ---
cd ../kubespray
./scripts/verify-offline.sh                      # exits 2 if the Nexus mirror is unreachable
ansible-playbook -i inventory/prod/hosts.yaml cluster.yml

# --- either way ---
make platform                                    # namespaces + quota before workloads
make addons                                      # ingress, cert-manager, metrics, Prometheus
kubectl apply -k manifests/workloads             # the reference set
make apply OVERLAY=staging
```

`01-init-control-plane.sh` validates the config with `kubeadm config validate` before it
touches anything, applies the CNI itself (the node stays NotReady until it does), and
prints join commands with a fresh token rather than the placeholder in the file.

## Verify

```bash
make validate              # yaml + kustomize render + kubeconform -strict
make -C kubeadm validate   # kubeadm config validate + audit policy + shellcheck
make diff OVERLAY=prod     # server-side diff, no apply
```

`make validate` is the gate CI runs: rendered overlays are schema-checked against
Kubernetes 1.31 with `kubeconform -strict`, so a typo in `securityContext` or a missing
`selector` fails before it reaches a cluster. `make -C kubeadm validate` is stricter where
it counts — `kubeadm config validate` rejects a field renamed between config versions,
which is exactly what a copied config contains.

## Security defaults, not options

- Pod Security Admission `restricted` on application namespaces, `baseline` on what needs
  it, `privileged` only for monitoring (node-exporter host access).
- Containers: `runAsNonRoot`, UID 65532, `readOnlyRootFilesystem`,
  `allowPrivilegeEscalation: false`, all capabilities dropped, `seccompProfile:
  RuntimeDefault`.
- `automountServiceAccountToken: false` on the workload SA.
- Default-deny NetworkPolicy, with explicit allows for ingress, Prometheus and DNS. The DNS
  egress rule is not optional: without it every lookup fails and looks like an application
  bug.
- API server: audit logging with 30-day retention (Secret bodies never logged),
  `NodeRestriction` + `PodSecurity` admission plugins, `Node,RBAC` authorization,
  `anonymous-auth=false`.
- etcd: 8 GiB quota (the 2 GiB default is the most common small-cluster outage), hourly
  compaction, verified snapshot, practised restore.
- Secrets never in git: `demo-api-db` is expected to come from an external secret operator
  or `kubectl create secret`. The RBAC file shows the pattern of granting read access by
  `resourceNames` only.

## Deliberate trade-offs

- **ipvs kube-proxy with `strictARP`** instead of kube-proxy-free Cilium: keeps the
  networking story simple; flip the CNI if you need eBPF.
- **`--kubelet-insecure-tls`** on metrics-server is there for kubeadm clusters with
  unapproved kubelet serving certs. Managed clusters should drop it.
- **`local-path` storage class** in the monitoring values: swap for your CSI. A single-node
  PV is not HA, and that is fine for metrics.
- **Stacked etcd**: one node loss is both an API server and an etcd vote, and three nodes
  tolerate exactly one. Right default up to five control planes;
  `kubeadm/docs/03-high-availability.md` states when to move to external etcd.

## Runbooks

| Runbook | Question it answers |
|---|---|
| `docs/runbooks/first-responder.md` | something is broken, where do I look first |
| `docs/runbooks/node-drain.md` | why is my drain hanging on a PDB |
| `docs/runbooks/cluster-upgrade.md` | the exact upgrade order, and why there is no rollback |
| `docs/runbooks/disaster-recovery.md` | etcd restore, practised quarterly |

## License

MIT
