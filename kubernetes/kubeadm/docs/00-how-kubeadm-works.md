# 00 — how kubeadm works

## The shape of the thing

kubeadm does not run a cluster. It writes files and starts the kubelet, and **the kubelet**
runs the control plane as static pods from `/etc/kubernetes/manifests/`. That single fact
explains most of the behaviour that surprises people:

- `kubectl delete pod -n kube-system kube-apiserver-cp1` comes back in 5 seconds. The
  kubelet's desired state is a file on disk, and the API server does not manage itself.
- If the API server is down, `kubectl` cannot fix it. You edit the manifest on the host, or
  `crictl ps` / `crictl logs` on the node. This is why `kubectl` alone is not enough on a
  control plane host.
- `systemctl restart kubelet` restarts **everything**: API server, controller manager,
  scheduler, etcd. On a single-control-plane cluster that is a full outage, not a reload.

## Init, phase by phase

`kubeadm init` is a sequence of 14+ phases. Each is re-runnable:

```bash
kubeadm init phase --help              # the list
kubeadm init phase certs all           # just the certificates
kubeadm init --skip-phases=certs,etcd  # rebuild the control plane around existing data
```

| Phase | Writes | Consequence of a bad result |
|---|---|---|
| `preflight` | nothing | kernel/CRI/port problems surface here, before it is expensive |
| `certs` | `/etc/kubernetes/pki/*` | a wrong CA SAN means every client fails TLS forever; the CA is not re-creatable |
| `kubeconfig` | `/etc/kubernetes/*.conf` | components cannot authenticate to each other |
| `etcd` | `/var/lib/etcd` | no etcd, no cluster |
| `control-plane` | `/etc/kubernetes/manifests/*.yaml` | static pods never start; `crictl ps` is empty |
| `kubelet-start` | `/var/lib/kubelet/config.yaml` + unit | the node never registers |
| `upload-config` | `kubeadm-config` ConfigMap | `kubeadm upgrade` cannot read what built the cluster |
| `upload-certs` | `kubeadm-certs` Secret (encrypted) | adding a control plane needs manual key copying |
| `mark-control-plane` | node label + taint | workloads scheduled onto control planes |
| `bootstrap-token` | token Secret | `kubeadm join` has no credential |
| `kubelet-finalize` | rotation config, removes bootstrap kubeconfig | a permanent token that never rotates |
| `addon/coredns`, `addon/kube-proxy` | Service, DaemonSet | in-cluster DNS fails: "no such host" for every Service name |

## Join, in two sentences

`kubeadm join` reads the bootstrap token and CA hash, authenticates to the API server with
that token, receives a signed kubelet client certificate (via the CSR API, auto-approved
for `system:bootstrappers`), writes its own kubeconfig, and starts the kubelet. For a
control-plane join it also receives the **certificate key** (from `--upload-certs`), which
decrypts the CA private key from the `kubeadm-certs` Secret — that is how a second control
plane can sign certs of its own.

## The objects kubeadm leaves behind

| Object | Where | Why it matters |
|---|---|---|
| `kubeadm-config` ConfigMap | `kube-system` | the cluster's own record of ClusterConfiguration; `kubeadm upgrade` reads it |
| `kubeadm-certs` Secret | `kube-system` | encrypted CA material, 2h TTL by default |
| `cluster-info` ConfigMap | `kube-public` | what an unauthenticated node reads to find the API server |
| bootstrap token Secret | `kube-system` | `bootstrap-token-<id>`, 24h TTL |
| `kube-proxy` ConfigMap | `kube-system` | kube-proxy's config, including the IPVS mode |
| `coredns` ConfigMap | `kube-system` | Corefile; the `forward` block is what breaks when DNS loops |

`kubectl -n kube-system get cm kubeadm-config -o yaml` is the answer to "what was this
cluster built with" — and after hand-editing node configs, it is the only record.

## What kubeadm deliberately does not do

| Not included | Why, and what to add instead |
|---|---|
| a CNI | kubeadm cannot pick your pod network. The node is `NotReady` until you apply one — that is working as intended, not a broken join |
| a VIP / load balancer | `controlPlaneEndpoint` is just a string; something must own that address (kube-vip here, HAProxy+keepalived or a hardware LB otherwise) |
| kubelet upgrades | `kubeadm upgrade` plans the control plane; the kubelet and kubectl are OS packages you upgrade per node, with a drain |
| certificate renewal automation | `kubeadm certs renew` exists, but nothing calls it. Kubelet certs rotate; the API server's do not |
| etcd backups | `kubeadm etcd` is not a thing. The snapshot (`etcdctl snapshot save`) and the cron that runs it are yours |
| HA etcd | stacked etcd is 3 members or 1; going beyond needs external etcd and its own design |

## Version model

kubeadm, kubelet and kubectl are pinned to the same minor (1.31.x here) and kubeadm
**refuses** to build a cluster whose `kubernetesVersion` differs from its own minor. The
version skew policy allows kubelet to be one minor behind the apiserver — that window is
what makes a rolling upgrade possible, and exceeding it is why an upgrade that "half
worked" cannot be finished.
