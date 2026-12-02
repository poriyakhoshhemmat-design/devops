# kubeadm — building the cluster by hand, phase by phase

kubespray (next door) is the maintained path. **This directory is the one that explains
what a cluster actually is**, because kubeadm makes you look at every piece: the
certificate authority, the static pods, the etcd member, the bootstrap token, the CNI.

That is not nostalgia. Every kubespray failure you will ever debug is one of these
mechanisms, and a team that only knows `ansible-playbook cluster.yml` cannot tell a bad
etcd quorum from a bad token.

## What `kubeadm init` actually does

It is not one step; it is phases, and each one is a checkpoint you can re-run:

| Phase | What it writes | If it fails |
|---|---|---|
| `preflight` | nothing — checks kernel, ports, CRI, swap | the node is not ready to be a control plane |
| `certs` | `/etc/kubernetes/pki` — CA, apiserver, etcd, sa.key | the CA is unrecoverable; nothing else matters |
| `kubeconfig` | `/etc/kubernetes/*.conf` (admin, controller-manager, scheduler, kubelet) | `kubectl` says "connection refused" |
| `etcd` | a member at `/var/lib/etcd` (stacked) | the API server never starts |
| `control-plane` | static pod manifests in `/etc/kubernetes/manifests` | `crictl ps` shows no apiserver |
| `kubelet-start` | `/var/lib/kubelet/config.yaml`, the kubelet unit | node never registers |
| `upload-config` | the `kubeadm-config` ConfigMap | a later `kubeadm upgrade` cannot read the cluster's own config |
| `upload-certs` | an encrypted copy of the CA in `kubeadm-certs` Secret | you cannot add a control plane without copying `/etc/kubernetes/pki` by hand |
| `mark-control-plane` | the `node-role.kubernetes.io/control-plane` label + taint | workloads land on control planes |
| `bootstrap-token` | a token Secret in `kube-system` | `kubeadm join` has nothing to authenticate with |
| `kubelet-finalize` | kubelet cert rotation config, removes the bootstrap kubeconfig | the kubelet keeps a token it never rotates |
| `addon/coredns`, `addon/kube-proxy` | Service + DaemonSet | DNS resolution fails inside pods, or Services do not route |

`kubeadm init --skip-phases=certs,etcd` is how you rebuild a control plane node whose
certs and etcd data already exist on disk. That flag is the difference between a 20-minute
node replacement and a 4-hour one.

## What ends up on a control plane node

```
/etc/kubernetes/
├── admin.conf, controller-manager.conf, scheduler.conf, kubelet.conf   ← kubeconfigs
├── pki/
│   ├── ca.crt / ca.key            ← the cluster CA, 10 years, back this up
│   ├── apiserver.crt / .key        ← 1 year
│   ├── apiserver-kubelet-client.*  ← 1 year
│   ├── front-proxy-ca.*            ← for aggregated APIs (metrics-server)
│   ├── sa.key / sa.pub             ← ServiceAccount token signing
│   └── etcd/                       ← server, peer, healthcheck certs + CA (separate)
├── manifests/                      ← STATIC PODS: kube-apiserver, controller-manager,
│                                      scheduler, etcd. The kubelet runs these directly;
│                                      the API server does not manage its own apiserver.
└── audit/policy.yaml
/var/lib/etcd/                      ← the whole cluster state
/var/lib/kubelet/config.yaml        ← the KubeletConfiguration from init-config.yaml
```

The static pod detail explains the most confusing class of Kubernetes behaviour: delete
the API server pod and it comes back, because the **kubelet** owns it and a file on disk
is its desired state. `kubectl delete pod -n kube-system kube-apiserver-cp1` returns
"pod deleted" and the pod is back in 5 seconds. Changing the API server means editing
`/etc/kubernetes/manifests/kube-apiserver.yaml` (or re-running `kubeadm init phase
control-plane`), not `kubectl edit`.

## The topology this directory builds

```
                    ┌── 10.10.10.10 (VIP, kube-vip ARP) ──┐
                    │                                     │
                cp1 .11                                cp2 .12        cp3 .13
          apiserver+etcd                      apiserver+etcd    apiserver+etcd
                    └────────── stacked etcd, 3 members ─────┘
                                     │
                    workers .21-.2x (containerd, calico, ipvs)
```

Every control plane runs apiserver + controller-manager + scheduler + etcd, and the VIP
moves by gratuitous ARP. Three members is the minimum for etcd quorum (2/3).
`docs/03-high-availability.md` covers why stacked etcd is the right default here and what
breaks when you make it external.

## Files

| Path | What it is |
|---|---|
| `config/init-config.yaml` | InitConfiguration + ClusterConfiguration + KubeletConfiguration, v1beta4, all three validated by `kubeadm config validate` |
| `config/join-controlplane.yaml` | joining cp2/cp3 — token, CA hash, `--certificate-key` |
| `config/join-worker.yaml` | joining a worker |
| `config/audit-policy.yaml` | audit levels chosen so Secret bodies never reach the log |
| `config/containerd.toml` | CRI config: SystemdCgroup + every registry mirrored through Nexus |
| `scripts/00-preflight.sh` | idempotent host prep: modules, sysctls, swap, containerd, kubelet/kubeadm from Nexus |
| `scripts/01-init-control-plane.sh` | init with the config above, prints the two join commands |
| `scripts/02-join-control-plane.sh` | join cp2/cp3 and verify etcd membership |
| `scripts/03-join-worker.sh` | join a worker and label it |
| `scripts/04-certificates.sh` | `check-expiry`, renewal, kubeconfig regeneration |
| `scripts/05-etcd-snapshot.sh` + `06-etcd-restore.sh` | snapshot to disk, restore with the real procedure |
| `scripts/07-upgrade.sh` | control plane one node at a time, kubelet per node, version skew checked |
| `scripts/verify-cluster.sh` | the 12 checks that say "this cluster is healthy" |
| `ansible/preflight.yml` | the preflight as a play, for a fleet |
| `docs/` | the ten documents below |

## Docs

| Doc | Question |
|---|---|
| `docs/00-how-kubeadm-works.md` | what init/join do, phase by phase, and what lands on disk |
| `docs/01-preflight.md` | the host requirements and why each one exists |
| `docs/02-control-plane-init.md` | the actual init, in order, with the output to expect |
| `docs/03-high-availability.md` | VIP, quorum, why 3, stacked vs external etcd |
| `docs/04-etcd.md` | quota, compaction, defrag, snapshot, restore |
| `docs/05-workers.md` | join, labels, taints, what "Ready" actually means |
| `docs/06-certificates.md` | the CA, the one-year certs, and renewal that does not break the cluster |
| `docs/07-upgrade.md` | the upgrade order and the absence of rollback |
| `docs/08-offline-nexus.md` | every image and binary from Nexus, and how to prove it |
| `docs/09-troubleshooting.md` | the failures you will actually hit, symptom → cause |

## Validate, then build

```bash
make -C kubernetes/kubeadm validate       # kubeadm config validate + yaml + shellcheck
make -C kubernetes/kubeadm init CP=10.10.10.11
make -C kubernetes/kubeadm join-cp CP=10.10.10.12
make -C kubernetes/kubeadm join-worker NODE=worker1 IP=10.10.10.21
```

`validate` is the gate: the three configs are checked by the **real kubeadm binary** for
the pinned version, which is stricter than a YAML parse — it rejects a field that was
renamed between v1beta3 and v1beta4, which is exactly the bug a copy-pasted config
contains.
