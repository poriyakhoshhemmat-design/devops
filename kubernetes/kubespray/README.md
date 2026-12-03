# kubespray — an installable cluster, offline, from Nexus

`../kubeadm/` is the hand-built path: nine scripts and ten documents, nothing hidden, and you
own every manifest. Kubespray is the other trade: a maintained playbook that installs
and **upgrades** a cluster (etcd, certificates, CNI, kube-proxy, the whole sequence) and
is the right choice the moment "how do we upgrade this at 02:00" has no answer.

```
kubespray v2.26.0 (pinned) ──▶ cluster.yml ──▶ 3 CP (stacked etcd) + 3 workers
                                    │
                    every binary and image from Nexus, not the internet
```

## Which path to use

| | `../kubeadm/` | `kubespray/` (this) |
|---|---|---|
| what it is | 3 scripts + config, ~200 lines you read once | a maintained playbook, ~200 roles |
| installs | the control plane; you add CNI/addons | everything: etcd, CNI, kube-proxy, container runtime, certs |
| upgrades | you write the plan (docs/runbooks/cluster-upgrade.md) | `upgrade-cluster.yml`, battle-tested, one node at a time |
| scale | you join nodes by hand | `scale.yml` from the inventory |
| removable | copy the scripts, delete nothing | a large dependency you upgrade on someone else's schedule |
| good for | learning, a lab, a cluster you want to understand line by line | production, especially with more than 3 nodes |

Both end in the same place: a cluster that `kustomize build ../production | kubectl
apply` can populate. The manifests do not care which one built it.

## Offline mode: the whole point of this directory

The nodes have **no route to the internet**. Everything comes from Nexus:

| What | From | Address |
|---|---|---|
| kubelet / kubectl / kubeadm | raw repository | `https://nexus.lab.internal:8443/repository/raw-hosted/kubespray/kubernetes/v1.31.4/bin/linux/amd64/` |
| etcd, CNI plugins, crictl, runc, helm | raw repository | same, flat layout |
| `registry.k8s.io/*` | `docker-k8s` proxy | `nexus.lab.internal:5001` |
| `quay.io/*` (calico, etcd) | `docker-quay` proxy | `nexus.lab.internal:5002` |
| `ghcr.io/*` | `docker-ghcr` proxy | `nexus.lab.internal:5003` |
| `gcr.io/*` (legacy) | `docker-gcr` proxy | `nexus.lab.internal:5004` |
| `docker.io/*` (pause, coredns) | `docker-proxy` | `nexus.lab.internal:5005` |

**One port per upstream** because Nexus binds one connector port per docker repository,
and a proxy cannot rewrite paths: `quay.io/calico/node` must stay `calico/node` on the
mirror or kubespray's image reference breaks.

That table exists in three files — `nexus/config/repos.groovy`,
`nexus/config/nginx-nexus.conf`, and `inventory/prod/group_vars/all/offline.yml`. Change the
port in one and you must change it in all three: a typo otherwise shows up 40 minutes into an
install, at the CNI step, after the control plane is already up.

## Layout

```
offline.yml                 the binaries→raw and images→proxy mapping (in group_vars/all/,
                            which kubespray auto-loads)
inventory/prod/
  hosts.yaml                3 control planes (stacked etcd) + 3 workers, IPs explicit
  group_vars/all/all.yml    kube-vip, containerd, DNS, etcd snapshots, no proxy vars
  group_vars/k8s_cluster/   kube_version, calico, CIDRs, IPVS, audit log, admission
scripts/
  mirror-to-nexus.sh        fetch upstream → push to Nexus (dry-run by default)
  verify-offline.sh         prove every artefact is present before touching a node
```

## Run it

```bash
# 1. fill the mirror (or verify someone already did)
./scripts/mirror-to-nexus.sh --apply
./scripts/verify-offline.sh          # exits 2 if Nexus is unreachable, 1 if something is missing

# 2. check the pinned kubespray against our variables (it renames things between minors)
make get                             # clones .kubespray/ at v2.26.0
make diff                            # ansible --check --diff: what would change on each node

# 3. install, then keep it converged
make cluster
make scale                           # after editing hosts.yaml
make upgrade                         # rolling, one node at a time
```

`make cluster` runs `verify-offline` first. Installing before the mirror is complete
wastes the run: kubespray fails at the first missing artefact and the control plane is
half-built.

## Production settings that are not defaults

| Setting | Value | Why |
|---|---|---|
| `kube_version` | pinned `v1.31.4` | a floating version turns a converge into an upgrade |
| `kube_vip_enabled` | true, ARP mode | the kubeconfig points at `10.10.10.10`, not at one node that will be drained |
| `etcd` | stacked on 3 control planes | odd count; 3 tolerates one loss, 5 costs two more machines |
| `etcd_backup_prefix` | `/var/backups/etcd/snapshot`, 7 kept | an etcd without snapshots is one defrag from a rebuild |
| `container_manager` | containerd | dockershim is gone; CRI-O is the other answer |
| `kube_network_plugin` | calico | NetworkPolicy enforcement, which `../manifests/netpol` assumes |
| `kube_proxy_mode` | ipvs | better with many services; nftables is newer and less proven here |
| `audit_log_*` | on, bounded (100 MB × 10, 30 days) | the only record of who changed the API; unbounded fills `/var/log` |
| `kubeconfig_localhost` | **false** | a cluster-admin kubeconfig on a laptop is a credential leak |
| `upstream_dns_servers` | `[]` | an offline cluster must not silently depend on an external resolver |
| `drain_timeout` | 180 s | a node that cannot drain must fail the run, not be skipped |

## Upgrade, in the order that works

```bash
# 1. snapshot etcd on each control plane and copy it OFF the node
ansible -i inventory/prod/hosts.yaml etcd -b -m shell -a 'etcdctl ... snapshot save /var/backups/etcd/manual.db'

# 2. bump kube_version in group_vars/k8s_cluster/k8s-cluster.yml (one minor at a time)
# 3. make sure the mirror has the new binary set
./scripts/mirror-to-nexus.sh --apply && ./scripts/verify-offline.sh

# 4. roll
make upgrade
```

Kubespray upgrades the control plane one node at a time, waits for the API to answer,
then the workers. It refuses to skip a minor version: 1.30 → 1.32 is two runs, and the
second one is where the deprecated API removal bites.

## Before you run it

| Check by hand | Why |
|---|---|
| the five `*_image_repo` ports, the six Nexus docker repos, the seven nginx listeners | they are the same table in three files; a mismatch fails at the CNI step |
| etcd membership is odd (3 control planes) | quorum 2 with 2 members is zero failure tolerance |
| the VIP is inside the node subnet, and every host has an address | kube-vip ARP needs L2 adjacency |
| `offline: true`, and every `*_download_url` points at your raw repo | one unredirected URL turns an air-gapped install into a 20-minute timeout |
| `mirror-to-nexus.sh` without `--apply` first | it prints every `skopeo copy` it would run, which is the fastest way to spot a wrong port |
| A real install, upgrade, or mirror run | **not executed** — there is no Nexus and no set of nodes reachable from this environment. `verify-offline.sh` is the first thing to run on a real host; it is written to exit 2 rather than pass when Nexus cannot be reached. |

Kubespray's variable names change between minor releases. This inventory targets
**v2.26.0**; when you bump `KUBESPRAY_VERSION`, diff `k8s-cluster.yml` against
`roles/kubespray-defaults/defaults/main/k8s-cluster.yml` — a renamed variable reverts to
its default silently, which is the one failure mode this directory cannot check for you.
