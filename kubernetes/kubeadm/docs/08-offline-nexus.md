# 08 — offline: every image and binary from Nexus

The nodes cannot reach the internet. That is a constraint, not an accident — and kubeadm
assumes the opposite in five separate places. Miss one and `kubeadm init` hangs on a
registry that will never answer, at the exact moment you have no cluster to debug with.

## The five places an image URL comes from

| # | Where | Set by | Without it |
|---|---|---|---|
| 1 | control plane images (`kube-apiserver`, `etcd`, `coredns`, `pause`) | `ClusterConfiguration.imageRepository` | init hangs pulling from `registry.k8s.io` |
| 2 | the CNI's images (calico-node, calico-kube-controllers) | the CNI manifest | the node stays `NotReady` |
| 3 | **pod** images from application manifests | the manifest's `image:` | `ImagePullBackOff`, which is a new pod, not the cluster |
| 4 | the sandbox/pause image | containerd's `sandbox_image` | every pod fails to start, including kube-system |
| 5 | anything a DaemonSet pulls (node-exporter, kube-proxy) | those manifests / the chart | partial monitoring, silent |

Each is a different mechanism. #1 is kubeadm's config, #4 is containerd's config, #2/#3/#5
are the manifests themselves. There is no single switch, which is why the Nexus proxy set
has one endpoint per upstream and the manifests all name it explicitly.

## The registry proxies

| Upstream | Nexus endpoint | Why separate |
|---|---|---|
| `registry.k8s.io` | `nexus.lab.internal:5001` | kubeadm images; also `pause`, `etcd`, `coredns` |
| `quay.io` | `nexus.lab.internal:5002` | Calico, Prometheus Operator, Cilium |
| `ghcr.io` | `nexus.lab.internal:5003` | kube-vip, external-secrets, kube-state-metrics |
| `gcr.io` | `nexus.lab.internal:5004` | older upstreams, some operator images |
| `docker.io` | `nexus.lab.internal:5005` | `library/*` and everything else |
| our own builds | `nexus.lab.internal:5005` (hosted) | images the pipeline pushed |

Path layout is preserved (a Docker registry proxy concatenates), so
`registry.k8s.io/kube-apiserver:v1.31.4` becomes
`nexus.lab.internal:5001/kube-apiserver:v1.31.4` — which is exactly what
`imageRepository: nexus.lab.internal:5001` produces.

**Why one endpoint per upstream instead of a single "docker proxy":** the path layouts are
incompatible (`docker.io/library/nginx` vs `registry.k8s.io/kube-apiserver`), and a proxy
that rewrites paths is a proxy with a rule nobody can see in `kubectl describe pod`. Nexus
`nexus/docs/02-repository-layout.md` has the full table. The same ports appear in
`kubernetes/kubespray/inventory/prod/group_vars/all/offline.yml`, in the Nexus repository
list and in the nginx `stream` block — keep the three in step, or an install dies at the CNI
step with a `skopeo` error nobody expects.

## Warm the cache before you need it

A pull-through proxy is empty on the first request. On an air-gapped network the proxy
cannot reach upstream at all, so the images must be **pre-seeded**:

```bash
# from a host WITH internet, into the Nexus, using skopeo
while read -r img; do
  dst="nexus.lab.internal:${img%%/*}"     # crude; the script below does it properly
  skopeo copy --all "docker://$img" "docker://nexus.lab.internal:5001/${img#*/}"
done < image-list.txt
```

`kubernetes/kubespray/scripts/mirror-to-nexus.sh` is the real implementation (dry-run
first, `--all` so multi-arch manifests are copied, and it derives the endpoint from the
upstream host). Here the list is:

```bash
# what this kubeadm path needs, at the pinned versions
kubeadm config images list --kubernetes-version v1.31.4 --image-repository nexus.lab.internal:5001
#   nexus.lab.internal:5001/kube-apiserver:v1.31.4
#   nexus.lab.internal:5001/kube-controller-manager:v1.31.4
#   nexus.lab.internal:5001/kube-scheduler:v1.31.4
#   nexus.lab.internal:5001/kube-proxy:v1.31.4
#   nexus.lab.internal:5001/coredns/coredns:v1.11.3
#   nexus.lab.internal:5001/pause:3.10
#   nexus.lab.internal:5001/etcd:3.5.15-0
```

`kubeadm config images list` reads the config file, so it resolves `imageRepository`
correctly — run it before init and paste the output into the mirror list. It does not pull,
so it works even when the proxy is empty.

## Prove it, do not assume it

```bash
# 1. is the proxy answering at all? (a 401 from /v2/ means yes, 000 means no)
curl -s -o /dev/null -w '%{http_code}\n' http://nexus.lab.internal:5001/v2/

# 2. can this node pull through it, with no internet?
sudo crictl pull nexus.lab.internal:5001/pause:3.10

# 3. does kubeadm agree with the config it will use?
kubeadm config images list --config init-config.yaml | head -3

# 4. after init: are the control plane pods actually using the Nexus path?
sudo crictl ps --name kube-apiserver -o json | grep -o '"image":"[^"]*"'
#   "image":"nexus.lab.internal:5001/kube-apiserver:v1.31.4"
```

Step 4 is the one that catches a config that was ignored: kubeadm reads
`ClusterConfiguration` from the **uploaded ConfigMap** on later phases, so editing the
file after init changes nothing.

## DNS, NTP and apt: the other offline traps

| Thing | Offline answer |
|---|---|
| `pkgs.k8s.io` (kubelet/kubeadm/kubectl) | Nexus raw proxy, configured as an apt source (`../docs/01-preflight.md`) |
| `dl.k8s.io` (binaries, `kubeadm` itself) | Nexus raw proxy; the packages are preferable |
| a CNI YAML from GitHub | mirrored into a Nexus raw hosted repo; `kubernetes/addons` references that URL |
| `time.nist.gov` | an internal NTP server; a drifting clock breaks tokens and TLS before anything else |
| Helm chart repos | `helm/` pins versions but the charts are fetched at deploy time — mirror them with `helm repo index` into a raw repo if the deploy host is also air-gapped |

The last row is the one that surprises people: an offline *cluster* with an online *admin
workstation* is fine, but a fully air-gapped install needs the charts mirrored too. State
which one you are; "offline" is a property of a path, not of a project.
