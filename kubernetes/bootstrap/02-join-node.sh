#!/usr/bin/env bash
# Join an additional node (control plane or worker) to an existing cluster.
#
#   sudo ./02-join-node.sh worker  <token> <ca-cert-hash>
#   sudo ./02-join-node.sh control-plane <token> <ca-cert-hash> <certificate-key>
#
# Values come from `kubeadm token create --print-join-command` and
# `kubeadm init phase upload-certs --upload-certs` on the first control plane.
set -Eeuo pipefail

ROLE="${1:-worker}"
TOKEN="${2:-}"
CA_HASH="${3:-}"
CERT_KEY="${4:-}"
API_ENDPOINT="${API_ENDPOINT:-10.10.10.10:6443}"

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root"
[ -n "$TOKEN" ] || die "usage: $0 <worker|control-plane> <token> <ca-cert-hash> [certificate-key]"
[ -n "$CA_HASH" ] || die "missing ca-cert-hash"
case "$ROLE" in worker|control-plane) ;; *) die "role must be worker or control-plane" ;; esac
if [ "$ROLE" = "control-plane" ] && [ -z "$CERT_KEY" ]; then
  die "control-plane join needs the certificate key from upload-certs"
fi

log "preflight"
swapoff -a
sed -ri '/\sswap\s/s/^#?/#/' /etc/fstab
modprobe overlay
modprobe br_netfilter
sysctl --system >/dev/null
systemctl is-active --quiet containerd || die "containerd is not running"

log "joining as $ROLE"
if [ "$ROLE" = "control-plane" ]; then
  kubeadm join "$API_ENDPOINT" \
    --token "$TOKEN" \
    --discovery-token-ca-cert-hash "$CA_HASH" \
    --control-plane \
    --certificate-key "$CERT_KEY" \
    --cri-socket unix:///run/containerd/containerd.sock
  install -d -m 700 /root/.kube
  cp -f /etc/kubernetes/admin.conf /root/.kube/config
else
  kubeadm join "$API_ENDPOINT" \
    --token "$TOKEN" \
    --discovery-token-ca-cert-hash "$CA_HASH" \
    --cri-socket unix:///run/containerd/containerd.sock
fi

log "verify from the first control plane"
printf '  kubectl get nodes -o wide\n  kubectl -n kube-system get pods\n'
