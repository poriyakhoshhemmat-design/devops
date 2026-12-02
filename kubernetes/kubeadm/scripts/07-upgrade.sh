#!/usr/bin/env bash
# Upgrade ONE node to the next minor. The cluster-level ordering is the caller's job.
#
#   sudo ./07-upgrade.sh --to v1.31.4 [--node-type control-plane|worker] [--apply]
#
# Default is a dry run: it prints the plan (`kubeadm upgrade plan` on a control plane) and
# changes nothing. --apply performs the upgrade for this node:
#
#   control plane:  drain -> kubeadm upgrade apply(node) -> kubelet/kubectl -> uncordon
#   worker:         drain -> kubeadm upgrade node    -> kubelet/kubectl -> uncordon
#
# There is no rollback (docs/07-upgrade.md). Before running with --apply on cp1, take a
# verified etcd snapshot (05-etcd-snapshot.sh) and read the release notes.
set -euo pipefail

TARGET=""
NODE_TYPE="worker"
APPLY=0
DRAIN_TIMEOUT="${DRAIN_TIMEOUT:-300s}"

while [ $# -gt 0 ]; do
  case "$1" in
    --to)         TARGET="$2"; shift 2 ;;
    --node-type)  NODE_TYPE="$2"; shift 2 ;;
    --apply)      APPLY=1; shift ;;
    --drain-timeout) DRAIN_TIMEOUT="$2"; shift 2 ;;
    -h|--help)    sed -n '2,17p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then printf 'must run as root\n' >&2; exit 2; fi
[ -n "$TARGET" ] || { printf 'missing --to vX.Y.Z\n' >&2; exit 2; }
case "$NODE_TYPE" in control-plane|worker) ;; *) printf 'bad --node-type\n' >&2; exit 2 ;; esac

CURRENT="$(kubeadm version -o short | sed 's/^v//')"
printf '== kubeadm on this node: %s -> target %s\n' "$CURRENT" "$TARGET"

# One minor at a time. kubeadm enforces this too; here it is a readable message instead of
# a wall of errors after packages were already replaced.
cur_minor="$(printf '%s' "$CURRENT" | cut -d. -f1-2)"
tgt_minor="$(printf '%s' "$TARGET" | sed 's/^v//' | cut -d. -f1-2)"
if [ "$cur_minor" != "$tgt_minor" ]; then
  printf 'REFUSING: %s -> %s crosses a minor. Upgrade to the next minor first.\n' "$cur_minor" "$tgt_minor" >&2
  exit 1
fi

NODE="$(hostname)"
KUBECTL="kubectl"

if [ "$NODE_TYPE" = "control-plane" ] && [ "$APPLY" -eq 1 ]; then
  # cp1 runs `apply`, everyone else `node`. Detected by whether this node holds the
  # cluster's own kubeadm-config with matching name, rather than by asking the operator.
  if [ "$(hostname -s)" = "$(awk '/name:/{print $2; exit}' /etc/kubernetes/admin.conf 2>/dev/null || true)" ] || \
     [ -f /etc/kubernetes/manifests/kube-apiserver.yaml ]; then
    printf '  note: this node runs the API server; use `kubeadm upgrade apply` on exactly ONE node\n'
  fi
fi

if [ "$APPLY" -eq 0 ]; then
  printf '== dry run\n'
  if [ "$NODE_TYPE" = "control-plane" ]; then
    kubeadm upgrade plan
  else
    printf '  worker upgrade has no plan output; the steps would be:\n'
    printf '    drain %s -> apt install kubeadm=%s -> kubeadm upgrade node -> kubelet+kubectl\n' "$NODE" "$TARGET"
    printf '  current kubelet: %s\n' "$(kubelet --version | awk '{print $2}')"
  fi
  printf '\nre-run with --apply to perform it on this node.\n'
  exit 0
fi

printf '== draining %s\n' "$NODE"
# --delete-emptydir-data is required for pods with emptyDir volumes; without it the drain
# stops on the first one and the upgrade never starts.
$KUBECTL drain "$NODE" --ignore-daemonsets --delete-emptydir-data --timeout="$DRAIN_TIMEOUT"

printf '== upgrading kubeadm package\n'
apt-mark unhold kubeadm >/dev/null
DEBIAN_FRONTEND=noninteractive apt-get install -y "kubeadm=${TARGET#v}-1.1"
apt-mark hold kubeadm >/dev/null
kubeadm version -o short

printf '== kubeadm upgrade\n'
if [ "$NODE_TYPE" = "control-plane" ]; then
  # `apply` is safe to re-run if it was interrupted at a phase; it resumes.
  kubeadm upgrade apply "v${TARGET#v}" --yes
else
  kubeadm upgrade node
fi

printf '== upgrading kubelet and kubectl\n'
apt-mark unhold kubelet kubectl >/dev/null
DEBIAN_FRONTEND=noninteractive apt-get install -y "kubelet=${TARGET#v}-1.1" "kubectl=${TARGET#v}-1.1"
apt-mark hold kubelet kubectl >/dev/null
systemctl daemon-reload
systemctl restart kubelet

printf '== uncordoning %s\n' "$NODE"
$KUBECTL uncordon "$NODE"

printf '\n== state\n'
$KUBECTL get nodes -o wide
printf '\nNext:\n'
printf '  * control plane: wait for `kubectl get --raw /readyz` = ok and 5 minutes of clean\n'
printf '    logs before the next node\n'
printf '  * upgrade the addons whose CRDs changed (ingress-nginx, cert-manager, operators)\n'
printf '  * KUBECTL_VERSION=%s make -C kubernetes validate   (manifests against the new minor)\n' "v${TARGET#v}"
