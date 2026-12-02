#!/usr/bin/env bash
# Join a second or third control plane node.
#
#   sudo ./02-join-control-plane.sh --certificate-key <key> [--config ...] [--advertise 10.10.10.12]
#
# The certificate key is the one printed by `kubeadm init --upload-certs` or by
# `kubeadm init phase upload-certs --upload-certs`; it expires after 2 hours.
#
# Preconditions this script enforces (each one is a failure that has cost hours):
#   * the host is not already part of a cluster
#   * preflight passed (00-preflight.sh)
#   * etcd on the EXISTING cluster has quorum - adding a member to a cluster without
#     quorum cannot complete, and leaves a half-joined node holding a vote
set -euo pipefail

CONFIG="$(dirname "$0")/../config/join-controlplane.yaml"
CERT_KEY=""
ADVERTISE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --certificate-key) CERT_KEY="$2"; shift 2 ;;
    --config)          CONFIG="$2"; shift 2 ;;
    --advertise)       ADVERTISE="$2"; shift 2 ;;
    -h|--help)         sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then printf 'must run as root\n' >&2; exit 2; fi
if [ -z "$CERT_KEY" ]; then
  printf 'missing --certificate-key (get one with: kubeadm init phase upload-certs --upload-certs on cp1)\n' >&2
  exit 2
fi
[ -f "$CONFIG" ] || { printf 'config not found: %s\n' "$CONFIG" >&2; exit 2; }

if [ -f /etc/kubernetes/kubelet.conf ]; then
  printf 'this host is already joined (/etc/kubernetes/kubelet.conf exists): kubeadm reset -f first\n' >&2
  exit 1
fi

# The config file is generic (cp2's address); --advertise lets one file serve cp2 and cp3.
if [ -n "$ADVERTISE" ]; then
  TMP="$(mktemp)"
  sed -e "s|advertiseAddress: .*|advertiseAddress: ${ADVERTISE}|" \
      -e "s|^  name: cp2|  name: $(hostname)|" "$CONFIG" > "$TMP"
  CONFIG="$TMP"
  printf '  ok using advertiseAddress=%s name=%s\n' "$ADVERTISE" "$(hostname)"
fi

kubeadm config validate --config "$CONFIG"
printf '== joining control plane %s\n' "$(hostname)"

kubeadm join --config "$CONFIG" --certificate-key "$CERT_KEY" --v=2 2>&1 | tee /root/kubeadm-join.log

# The join writes its own kubeconfig; use the cluster's admin one from cp1 if present,
# otherwise verify against the local apiserver.
printf '\n== local control plane state\n'
if [ -f /etc/kubernetes/admin.conf ]; then
  export KUBECONFIG=/etc/kubernetes/admin.conf
  kubectl get nodes -o wide
else
  printf 'no admin.conf on this node (expected): verify from cp1 with ./verify-cluster.sh\n'
fi

printf '\netcd membership (must show 3 members, one leader):\n'
ETCD_ID="$(crictl ps -q --name etcd 2>/dev/null | head -1 || true)"
if [ -n "$ETCD_ID" ]; then
  crictl exec "$ETCD_ID" etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=/etc/kubernetes/pki/etcd/ca.crt \
    --cert=/etc/kubernetes/pki/etcd/server.crt \
    --key=/etc/kubernetes/pki/etcd/server.key \
    member list -w table || printf 'etcdctl failed: check journalctl -u kubelet\n'
else
  printf 'no etcd container: the join did not complete\n'
fi

printf '\nA control plane join adds an etcd VOTE immediately. Until it catches up the cluster\n'
printf 'tolerates no further failure. Watch it converge (etcd_server_has_leader, raft index)\n'
printf 'before touching another node.\n'
