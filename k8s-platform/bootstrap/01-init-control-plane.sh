#!/usr/bin/env bash
# Bring up the first control-plane node.
# Run as root on cp1 after: containerd, kubelet, kubeadm, kubectl installed and
# swap disabled (see docs/runbooks/first-responder.md for the preflight list).
set -Eeuo pipefail

CONFIG="${CONFIG:-bootstrap/kubeadm-config.yaml}"
POD_CIDR="10.244.0.0/16"

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root"
command -v kubeadm >/dev/null || die "kubeadm not installed"
[ -f "$CONFIG" ] || die "config not found: $CONFIG"

log "preflight: swap / kernel modules / sysctls"
swapoff -a
sed -ri '/\sswap\s/s/^#?/#/' /etc/fstab
modprobe overlay
modprobe br_netfilter
printf '%s\n' overlay br_netfilter > /etc/modules-load.d/k8s.conf
cat > /etc/sysctl.d/99-kubernetes.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
net.ipv4.conf.all.forwarding        = 1
EOF
sysctl --system >/dev/null

log "preflight: containerd running"
systemctl is-active --quiet containerd || die "containerd is not running"
crictl info >/dev/null 2>&1 || log "warning: crictl cannot reach containerd - check /etc/crictl.yaml"

log "kubeadm init (first control plane)"
kubeadm init --config "$CONFIG" --upload-certs --skip-phases=addon/kube-proxy 2>&1 | tee /root/kubeadm-init.log

log "kubeconfig for root and the invoking user"
mkdir -p /root/.kube
cp -f /etc/kubernetes/admin.conf /root/.kube/config
chmod 600 /root/.kube/config
if [ -n "${SUDO_USER:-}" ]; then
  install -d -o "$SUDO_USER" -g "$SUDO_USER" "/home/$SUDO_USER/.kube"
  install -o "$SUDO_USER" -g "$SUDO_USER" -m 600 /etc/kubernetes/admin.conf "/home/$SUDO_USER/.kube/config"
fi

log "join commands (valid 24h, certs 2h)"
kubeadm token create --print-join-command
kubeadm init phase upload-certs --upload-certs | tail -1

log "next: install a CNI, then the addons"
printf '  kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml\n'
printf '  make addons\n'
printf '\nPod CIDR expected by flannel: %s - keep it identical to networking.podSubnet\n' "$POD_CIDR"
