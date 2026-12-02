# 01 — preflight: what a node must be before kubeadm will use it

`kubeadm init` runs preflight itself and fails loudly. This document is the list of what
it checks and what each failure means, so a failure is a known thing rather than a search.

## The requirements, with the reason

| Requirement | Check | Why it exists |
|---|---|---|
| unique hostname, resolvable | `hostnamectl`, `/etc/hosts` | the node name is its identity; a duplicate silently replaces a node |
| no swap | `swapon --show` empty | the scheduler counts memory it can evict; swap breaks that contract (swap support is beta, off by default) |
| 2 vCPU minimum | `nproc` | etcd and the apiserver are latency-sensitive; 1 vCPU makes election timeouts random |
| 1.7 GB + free | `free -m` | apiserver + etcd + kubelet RSS |
| ports free | see table below | a bound port is a leftover node or another service |
| `br_netfilter`, `overlay` | `lsmod` | pod-to-pod traffic across the bridge; overlayfs for containerd |
| `net.bridge.bridge-nf-call-iptables=1` | `sysctl` | **without it, Service ClusterIPs do not work** — every Service times out, and it looks like a CNI bug |
| `net.ipv4.ip_forward=1` | `sysctl` | pod egress |
| clock in sync | `timedatectl` | expired tokens and bizarre cert errors are usually a clock off by minutes |
| cgroup v2 | `stat -fc %T /sys/fs/cgroup` → `cgroup2fs` | containerd with SystemdCgroup expects it on modern distros |
| containerd running | `systemctl is-active containerd` | `criSocket` in the config points at it |
| kubelet/kubeadm/kubectl same minor | `--version` | kubeadm refuses a version mismatch, and a skew >1 minor is unsupported |

## Ports

| Node role | Port | What |
|---|---|---|
| control plane | 6443 | kube-apiserver |
| control plane | 2379–2380 | etcd client / peer |
| control plane | 10257 | controller-manager (metrics, TLS) |
| control plane | 10259 | scheduler (metrics, TLS) |
| all | 10250 | kubelet API (what `kubectl logs/exec` uses) |
| all | 10256 | kube-proxy health |
| all | 30000–32767 | NodePort range, if you use NodePort rather than an ingress |
| workers | 179, IP-in-IP | Calico BGP / overlay traffic between nodes |

A node behind a firewall that blocks 2379 between control planes gets an etcd that never
forms a quorum, and kubeadm's error is a timeout on join rather than "port blocked".

## The sysctls, as they must survive a reboot

```bash
cat >/etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF

cat >/etc/sysctl.d/99-kubernetes.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
# Calico in IP-in-IP mode needs a higher rp_filter tolerance; strict mode drops the
# encapsulated packets and pods on different nodes cannot talk, with no error.
net.ipv4.conf.all.rp_filter         = 1
EOF

sysctl --system
```

Writing them to `/etc/sysctl.d/` matters: a `sysctl -w` is gone after reboot, and the
symptom (pods that work until the node reboots, then cannot reach anything) is one of the
worst to diagnose.

## Swap

```bash
swapoff -a
sed -i '/ swap / s/^/#/' /etc/fstab      # otherwise it returns on reboot
```

Kubernetes 1.31 has `NodeSwap` in beta: swap **can** work, with
`failSwapOn: false` and a `memorySwap.swapBehavior`. It is not enabled here because the
eviction model was designed without it, and a node that swaps is a node whose pods get
OOM-killed by the kernel instead of evicted by the kubelet — the pod disappears with no
event and no reason.

## Clock

A clock drift of 5 minutes is enough to make bootstrap tokens "expired", break JWT
authentication in aggregated APIs and produce certificate "not yet valid" errors.
`chrony` or `systemd-timesyncd` must be enabled and synced:

```bash
timedatectl set-ntp true
chronyc tracking | head -3      # or: timedatectl show-timesync --all
```

## Install the packages from Nexus

The offline rule applies to the OS packages too — `pkgs.k8s.io` is not reachable from a
node whose only route is the lab network:

```bash
# Nexus raw proxy of pkgs.k8s.io, configured as an apt source
curl -fsSL https://nexus.lab.internal:8443/repository/raw-proxy-pkgs-k8s/prod/apt/dists/stable/v1.31/Release.key \
  | gpg --dearmor -o /etc/apt/keyrings/kubernetes.gpg
echo "deb [signed-by=/etc/apt/keyrings/kubernetes.gpg] http://nexus.lab.internal:8443/repository/raw-proxy-pkgs-k8s/prod/apt/ /" \
  > /etc/apt/sources.list.d/kubernetes.list
apt-get update && apt-get install -y kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl      # an unattended-upgrade must not change the version
```

`apt-mark hold` is not optional: an automatic upgrade of kubelet alone breaks the version
skew rule while the control plane is still on the old minor, and the failure looks like a
networking bug because the kubelet stops registering.

## The script

`../scripts/00-preflight.sh` runs all of the above idempotently and prints a table. It exits
non-zero on anything that would make init fail — including "containerd is running but its
SystemdCgroup does not match the kubelet config", which kubeadm does not check and which
produces pods that start and immediately die.
