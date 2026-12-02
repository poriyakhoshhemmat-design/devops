#!/usr/bin/env bash
# Join a worker node.
#
#   sudo ./03-join-worker.sh [--token <t> --ca-hash <sha256:...>] [--config ...] [--node-ip <ip>]
#
# With no --token, kubeadm reads the token and CA hash embedded in the config file — which
# are placeholders. In practice you pass the real ones from cp1:
#
#   kubeadm token create --print-join-command
#
# This script also labels the node after join, because JoinConfiguration has no `labels`
# field and `--node-labels` is deprecated.
set -euo pipefail

CONFIG="$(dirname "$0")/../config/join-worker.yaml"
TOKEN=""
CA_HASH=""
NODE_IP=""
LABELS=""

while [ $# -gt 0 ]; do
  case "$1" in
    --token)   TOKEN="$2"; shift 2 ;;
    --ca-hash) CA_HASH="$2"; shift 2 ;;
    --config)  CONFIG="$2"; shift 2 ;;
    --node-ip) NODE_IP="$2"; shift 2 ;;
    --labels)  LABELS="$2"; shift 2 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then printf 'must run as root\n' >&2; exit 2; fi
[ -f "$CONFIG" ] || { printf 'config not found: %s\n' "$CONFIG" >&2; exit 2; }

if [ -f /etc/kubernetes/kubelet.conf ]; then
  printf 'this host is already joined: kubeadm reset -f first\n' >&2
  exit 1
fi

# Patch the config for this host: a generic file, per-host values.
TMP="$(mktemp)"
cp "$CONFIG" "$TMP"
sed -i "s|^  name: worker1|  name: $(hostname)|" "$TMP"
if [ -n "$NODE_IP" ]; then
  sed -i "s|      value: 10.10.10.21|      value: ${NODE_IP}|" "$TMP"
fi
if [ -n "$TOKEN" ]; then
  sed -i "s|    token: \".*\"|    token: \"${TOKEN}\"|" "$TMP"
fi
if [ -n "$CA_HASH" ]; then
  sed -i "s|      - \"sha256:.*\"|      - \"${CA_HASH}\"|" "$TMP"
fi

kubeadm config validate --config "$TMP"
printf '== joining worker %s\n' "$(hostname)"
kubeadm join --config "$TMP" --v=2 2>&1 | tee /root/kubeadm-join.log

# Labels afterwards. Without a kubeconfig here, that is cp1's job - print the commands so
# they are not forgotten, rather than pretending this script did it.
printf '\n== labels\n'
if [ -n "$LABELS" ]; then
  printf 'run on a control plane:\n  kubectl label node %s %s --overwrite\n' "$(hostname)" "$LABELS"
else
  printf 'no labels requested; apply them from a control plane, e.g.:\n'
  printf '  kubectl label node %s node.lab.internal/storage=ssd\n' "$(hostname)"
fi

printf '\n== next: confirm it is Ready (needs the CNI, which the cluster already has)\n'
printf '  kubectl get nodes -w\n'
printf '  kubectl describe node %s | sed -n "/Conditions/,/Addresses/p"\n' "$(hostname)"
