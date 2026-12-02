# 02 — bringing up the first control plane

## Order

```
0. every node: preflight (modules, sysctls, swap, containerd, packages)
1. cp0 gateway: kube-vip static pod manifest, so the VIP exists before init  ← optional but
                                                                               do it first
2. cp1: containerd config + restart
3. cp1: kubeadm init --config config/init-config.yaml --upload-certs
4. cp1: install the CNI               (node goes Ready only now)
5. cp1: copy the admin kubeconfig off the node
6. cp2, cp3: kubeadm join ... --certificate-key  (docs/03-high-availability.md)
7. workers: kubeadm join              (docs/05-workers.md)
8. addons: ingress-nginx, cert-manager, metrics-server, Prometheus (kubernetes/addons)
```

Step 1 exists because `controlPlaneEndpoint: 10.10.10.10:6443` must resolve and accept
connections **before** init writes kubeconfigs pointing at it. Without kube-vip (or a
hardware LB) the init itself fails at `kubeconfig` phase with a connection timeout to the
VIP.

## The command

```bash
sudo kubeadm init \
  --config /root/init-config.yaml \
  --upload-certs \
  --v=2 2>&1 | tee /root/kubeadm-init.log
```

`--upload-certs` is what makes `--certificate-key` work later. Without it, adding a
control plane means `scp`-ing `/etc/kubernetes/pki` — including `ca.key` — which is the
step where clusters get two CAs by accident.

## What the output tells you

```
[init] Using Kubernetes version: v1.31.4
[certs] Generating "ca" certificate and key
[certs] Generating "apiserver" certificate and key
[certs] apiserver serving cert is signed for DNS names [cp1 kubernetes kubernetes.default ...
        and IPs [10.96.0.1 10.10.10.10 10.10.10.11 ...]]        ← the certSANs, check them
[kubeconfig] Writing "admin.conf" kubeconfig file
[etcd] Creating static Pod manifest for local etcd
[control-plane] Using manifest folder "/etc/kubernetes/manifests"
[kubelet] Writing kubelet environment file
[mark-control-plane] Marking the node cp1 as control-plane
[bootstrap-token] Using token: abcdef.0123456789abcdef
[addons] Applied essential addon: CoreDNS
[addons] Applied essential addon: kube-proxy

Your Kubernetes control-plane has initialized successfully!

To start using your cluster, you need to run the following as a regular user:
  mkdir -p $HOME/.kube
  sudo cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
  sudo chown $(id -u):$(id -g) $HOME/.kube/config

You should now deploy a pod network to the cluster.
kubeadm join 10.10.10.10:6443 --token abcdef.0123456789abcdef \
        --discovery-token-ca-cert-hash sha256:... \
        --control-plane --certificate-key ...
```

Two things to read carefully in that output:

1. **the SAN list** — if the VIP (`10.10.10.10`) is missing, every kubeconfig written
   against the VIP fails with `x509: certificate is valid for cp1, kubernetes, ... not
   10.10.10.10`. Fix: add it to `apiServer.certSANs` and `kubeadm init phase certs
   apiserver` again.
2. **the token** — 24h. A join tomorrow needs `kubeadm token create --print-join-command`.

## Immediately after init

```bash
export KUBECONFIG=/etc/kubernetes/admin.conf

# 1. the node exists but is NotReady - that is correct until a CNI is installed
kubectl get nodes

# 2. the control plane pods, from the host (they are static pods)
sudo crictl ps | grep -E 'kube-apiserver|etcd|controller-manager|scheduler'

# 3. etcd is a single-member cluster right now
sudo crictl exec $(sudo crictl ps -q --name etcd) etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  member list -w table

# 4. the CNI - until this lands the node stays NotReady and CoreDNS stays Pending
kubectl apply -f https://nexus.lab.internal:8443/repository/raw-hosted/cni/calico-3.29.1.yaml
kubectl -n kube-system wait --for=condition=Ready pod -l k8s-app=calico-node --timeout=180s
kubectl get nodes -w        # now Ready
```

`crictl` rather than `kubectl` for the static pods is deliberate: when the API server is
the thing that is broken, `kubectl` cannot tell you anything, and `crictl` talks to
containerd directly.

## The admin kubeconfig is a cluster-admin credential

`/etc/kubernetes/admin.conf` is `system:masters`: unrestricted, unrevocable without
rotating the CA. Treat it as root:

- do not copy it to a laptop "for convenience"; use OIDC users (`kubernetes/platform`) or
  a short-lived token
- if it leaks: `kubeadm init phase kubeconfig admin` regenerates the file, but every copy
  already taken stays valid — the CA is the only revocation point, and rotating it means
  reissuing every certificate in the cluster

## When init fails

| Symptom | Actual cause |
|---|---|
| `[preflight] Some fatal errors occurred: [ERROR Swap]: running with swap on` | `/etc/fstab` still has the swap line |
| `failed to pull image "registry.k8s.io/..."` | `imageRepository` not set, or the Nexus proxy is unreachable — check `curl nexus:5001/v2/` |
| `[kubelet-check] Initial timeout of 40s passed` | the kubelet started but the API server did not: `journalctl -u kubelet -n 50`, then `crictl logs` the apiserver |
| `error execution phase kubelet-start: ... failed to run Kubelet: misconfiguration: kubelet cgroup driver: "systemd" is different from docker cgroup driver: "cgroupfs"` | `SystemdCgroup = true` missing in `containerd.toml` |
| `[ERROR Port-6443]: Port 6443 is in use` | a previous `kubeadm init` left static pods running: `kubeadm reset -f` first |
| `[ERROR FileAvailable--etc-kubernetes-manifests-kube-apiserver.yaml]` | same: reset, or `--skip-phases` if deliberately rebuilding |
| init succeeds, `kubectl` says `connection refused` | `KUBECONFIG` not exported, or the VIP has no owner yet |

Full set in `../docs/09-troubleshooting.md`.
