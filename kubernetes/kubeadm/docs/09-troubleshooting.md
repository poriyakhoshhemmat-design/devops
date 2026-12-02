# 09 — troubleshooting: symptom → cause

Every entry below is a real failure mode of the path in this directory, with the command
that distinguishes it. Start with the node, not the cluster: `kubectl` goes through the API
server, and when that is the broken part, `crictl` and `journalctl` are the only tools.

## During init

| Symptom | Likely cause | Check |
|---|---|---|
| `[preflight] Some fatal errors: running with swap on` | `/etc/fstab` re-enabled it after reboot | `swapon --show`, `grep swap /etc/fstab` |
| `[ERROR Port-6443]: Port 6443 is in use` | a previous init left static pods running | `sudo crictl ps`, then `kubeadm reset -f` |
| `[ERROR FileAvailable--etc-kubernetes-manifests-...]` | same, or a half-finished init | `ls /etc/kubernetes/manifests` |
| `[ERROR NumCPU]: the number of available CPUs 1 is less than the required 2` | 1 vCPU VM | give it 2, or (lab only) `--ignore-preflight-errors=NumCPU` |
| `[kubelet-check] Initial timeout of 40s passed` | kubelet started, apiserver did not | `journalctl -u kubelet -n 60`, then `sudo crictl logs <apiserver-id>` |
| `failed to run Kubelet: misconfiguration: kubelet cgroup driver "systemd" is different from docker cgroup driver "cgroupfs"` | `SystemdCgroup = true` missing in containerd | `containerd config dump \| grep SystemdCgroup` |
| `unable to pull images: ... dial tcp registry.k8s.io: i/o timeout` | `imageRepository` not set, or proxy unreachable | `curl -o /dev/null -w '%{http_code}' nexus:5001/v2/` |
| `error execution phase wait-control-plane: couldn't initialize a Kubernetes cluster` | etcd did not start with the API server | `sudo crictl logs $(sudo crictl ps -q --name etcd)` |
| init OK, `kubectl` → `connection refused` | `KUBECONFIG` unset, or the VIP has no owner | `curl -k https://10.10.10.10:6443/healthz`, `kubectl config view --minify` |

## After init, cluster exists but is broken

| Symptom | Likely cause | Check |
|---|---|---|
| node `NotReady`, `cni config uninitialized` | no CNI applied yet — **expected** until step 4 | `kubectl get ds -A \| grep -i calico` |
| node `NotReady` with a CNI installed | CNI pods cannot start: image, or the pod CIDR mismatch | `kubectl -n kube-system logs ds/calico-node -c install-cni` |
| pods `Pending`, `0/3 nodes available: Insufficient cpu` | requests, not utilisation — the scheduler packs by request | `kubectl describe pod` → Events; `kubectl describe node \| grep -A5 Allocated` |
| pods `ContainerCreating` forever | CSI/CNI not ready, or a Secret volume that does not exist | Events: `failed to mount`, `secret not found` |
| `no such host` for a Service name inside a pod | CoreDNS not running, or the Service has no endpoints | `kubectl -n kube-system get pods -l k8s-app=kube-dns`; `kubectl get endpoints <svc>` |
| DNS works for cluster names, fails for external | upstream forwarder unreachable from the node | `kubectl -n kube-system logs deploy/coredns` → `forward . 8.8.8.8` failing |
| `kubectl logs` → `error: unable to upgrade connection: Forbidden` | RBAC on `pods/log`, or `apiserver-kubelet-client` cert expired | `kubectl auth can-i get pods/log -n x`, `kubeadm certs check-expiry` |
| Services time out, pods can reach each other by IP | `br_netfilter` / `bridge-nf-call-iptables=0` | `sysctl net.bridge.bridge-nf-call-iptables` |
| `kubectl top` → `metrics not available` | metrics-server cannot scrape kubelets (TLS) | `kubectl -n kube-system logs deploy/metrics-server` → `x509` |

## etcd

| Symptom | Likely cause | Check |
|---|---|---|
| every write fails, reads work, apiserver logs `mvcc: database space exceeded` | quota hit | `etcdctl endpoint status` → `DB SIZE` at quota; `etcdctl alarm list` |
| `etcdserver: no leader` | lost quorum: < (n/2+1) members reachable | `etcdctl endpoint health --cluster` |
| one member keeps logging `lost the TCP streaming connection` | peer network latency or a saturated disk | `etcd_disk_wal_fsync_duration_seconds` in Prometheus |
| backend file huge, data small | no compaction/defrag | `etcd_mvcc_db_total_size_in_bytes` vs `_in_use_in_bytes` |
| restore "worked" but no leader | more than one member restored, or old data dirs kept | one member only; others joined with an empty `/var/lib/etcd` |

## Join

| Symptom | Likely cause | Check |
|---|---|---|
| `could not find a JWS signature in the cluster-info ConfigMap` | the token cannot read `cluster-info` — wrong host/port | `curl -k https://10.10.10.10:6443/api/v1/namespaces/kube-public/configmaps/cluster-info` |
| `[discovery] errors encountered while discovering extensions: ... x509` | wrong CA hash | re-run `kubeadm token create --print-join-command` |
| `error execution phase preflight: [ERROR FileAvailable--etc-kubernetes-pki-ca.crt]` | the node already has PKI from a previous life | `kubeadm reset -f` then remove `/etc/kubernetes/pki` |
| `[ERROR Swap]` on join | swap, again (per node) | `swapon --show` |
| join succeeds, node name is wrong | `nodeRegistration.name` vs hostname | `kubectl get nodes`; delete and rejoin with the right name |
| control-plane join hangs on `[etcd] Waiting for the new etcd member to join` | the existing cluster is unhealthy or has no quorum | check `etcdctl endpoint health --cluster` on cp1 **first** |

## Certificates and time

| Symptom | Likely cause | Check |
|---|---|---|
| `x509: certificate has expired or is not yet valid` | 1-year certs on a cluster nobody upgraded | `kubeadm certs check-expiry` |
| `x509: certificate is valid for cp1, kubernetes, ... not 10.10.10.10` | the VIP is not in `certSANs` | `openssl s_client -connect 10.10.10.10:6443 \| openssl x509 -noout -text \| grep -A1 'Alternative'` |
| `tls: failed to verify certificate: x509: certificate signed by unknown authority` after cert-manager work | cainjector down, not cert-manager | `kubectl -n cert-manager logs deploy/cert-manager-cainjector` |
| token "expired" minutes after creation | clock skew | `timedatectl`, `chronyc tracking` |
| everything fine, then at 03:00 the cluster 500s | a cron that renews certs but does not restart the static pods | `sudo crictl ps -o json \| grep image` vs `openssl x509 -dates` on disk |

## The three commands to run first, always

```bash
# 1. is the control plane answering, and are its components healthy?
kubectl get --raw /readyz?verbose

# 2. what does the node think?
kubectl describe node <node> | sed -n '/Conditions/,/Addresses/p'

# 3. what is the kubelet complaining about? (the API server cannot tell you this)
sudo journalctl -u kubelet --since '10 min ago' --no-pager | tail -40
```

`/readyz?verbose` is underused: it names the failing check (`etcd`, `poststarthook/rbac`,
`informers`) instead of a generic 500, which is the difference between a 5-minute and a
50-minute diagnosis.
