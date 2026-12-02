#!/usr/bin/env bash
# Initialise the first control plane node.
#
#   sudo ./01-init-control-plane.sh [--config /root/init-config.yaml] [--yes]
#
# What it does, in order:
#   1. refuses to run if a cluster already exists on this host (that is a reset decision,
#      not something a script should take for granted)
#   2. writes the audit policy and mounts directory the config references
#   3. kubeadm init --upload-certs, so cp2/cp3 can join with --certificate-key
#   4. prints the two join commands with a FRESH token and the CA hash
#   5. applies the CNI, because the node stays NotReady until something provides one
#
# It does not: install packages, configure containerd, or create the VIP. Those are
# 00-preflight.sh and the kube-vip manifest (docs/03-high-availability.md), deliberately —
# they are different failure domains.
set -euo pipefail

CONFIG="${CONFIG:-$(dirname "$0")/../config/init-config.yaml}"
AUDIT_DIR="${AUDIT_DIR:-/etc/kubernetes/audit}"
LOG_DIR="${LOG_DIR:-/var/log/kubernetes/audit}"
CNI_URL="${CNI_URL:-https://nexus.lab.internal:8443/repository/raw-hosted/cni/calico-3.29.1.yaml}"
ASSUME_YES=0

while [ $# -gt 0 ]; do
  case "$1" in
    --config) CONFIG="$2"; shift 2 ;;
    --yes)    ASSUME_YES=1; shift ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then printf 'must run as root\n' >&2; exit 2; fi
[ -f "$CONFIG" ] || { printf 'config not found: %s\n' "$CONFIG" >&2; exit 2; }

# 1. A cluster on this host means a previous life. Resetting is a human decision.
if [ -f /etc/kubernetes/admin.conf ]; then
  printf '/etc/kubernetes/admin.conf exists: this host is already a control plane.\n' >&2
  printf 'To rebuild it: kubeadm reset -f && rm -rf /var/lib/etcd, then re-run.\n' >&2
  exit 1
fi

# The config must validate against the installed kubeadm before it is used: a v1beta3 file
# read by a v1beta4 binary fails mid-init, after certificates have been written.
printf '== validating %s\n' "$CONFIG"
kubeadm config validate --config "$CONFIG"
printf '  ok\n'

# 2. The API server mounts these paths (apiServer.extraVolumes). If they do not exist,
# kubeadm creates them, but the audit policy must already be there or the API server
# starts with `--audit-policy-file` pointing at nothing and refuses to start.
mkdir -p "$AUDIT_DIR" "$LOG_DIR"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cp -f "${SCRIPT_DIR}/../config/audit-policy.yaml" "${AUDIT_DIR}/policy.yaml"
chmod 0600 "${AUDIT_DIR}/policy.yaml"
printf '  ok audit policy -> %s/policy.yaml\n' "$AUDIT_DIR"

# 3. init. Tee the output: the join commands and the certificate key are only printed here.
printf '== kubeadm init (this takes a few minutes)\n'
if [ "$ASSUME_YES" -eq 0 ]; then
  printf 'proceed? [y/N] '
  read -r reply
  case "$reply" in y|Y|yes) ;; *) printf 'aborted\n'; exit 0 ;; esac
fi

kubeadm init --config "$CONFIG" --upload-certs --v=2 2>&1 | tee /root/kubeadm-init.log

# 4. A fresh token: the one embedded in the config file is a placeholder, and a token in
# git is a token that can join a node until it expires.
printf '\n== join commands (token valid 24h)\n'
kubeadm token create --print-join-command

CERT_KEY="$(grep -oE 'certificate key: [a-f0-9]+' /root/kubeadm-init.log | tail -1 | awk '{print $3}' || true)"
if [ -n "$CERT_KEY" ]; then
  printf '\ncontrol plane key: %s   (expires in 2h; re-issue with: kubeadm init phase upload-certs --upload-certs)\n' "$CERT_KEY"
fi

# 5. The CNI. Until this lands the node is NotReady and CoreDNS is Pending - which is the
# expected state, not a broken cluster.
printf '\n== installing CNI from %s\n' "$CNI_URL"
if ! kubectl --kubeconfig /etc/kubernetes/admin.conf apply -f "$CNI_URL"; then
  printf 'CNI apply failed: the node stays NotReady until it is fixed (%s)\n' "$CNI_URL" >&2
  exit 1
fi

printf '\nwaiting for calico-node to be Ready (up to 3 min)...\n'
kubectl --kubeconfig /etc/kubernetes/admin.conf -n kube-system wait \
  --for=condition=Ready pod -l k8s-app=calico-node --timeout=180s || true

printf '\n== node state\n'
kubectl --kubeconfig /etc/kubernetes/admin.conf get nodes -o wide

printf '\nnext:\n'
printf '  1. mkdir -p ~/.kube && cp /etc/kubernetes/admin.conf ~/.kube/config\n'
printf '  2. join cp2/cp3:  ./02-join-control-plane.sh --certificate-key <key>\n'
printf '  3. join workers:   ./03-join-worker.sh\n'
printf '  4. verify:         ./verify-cluster.sh\n'
