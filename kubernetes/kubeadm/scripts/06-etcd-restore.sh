#!/usr/bin/env bash
# etcd restore. The most dangerous script in this repository, so it is the most paranoid.
#
#   sudo ./06-etcd-restore.sh --snapshot /var/backups/etcd/etcd-2026...db --confirm
#
# It refuses to run unless:
#   * --confirm is passed (a restore is always deliberate)
#   * exactly ONE etcd is reachable from this host (restoring a member of a live quorum
#     creates divergent state, and "fixing" it means a second restore)
#   * the snapshot passes `snapshot status` (an unverified file is not a backup)
#   * the operator has confirmed the other control planes are stopped/reset - this script
#     prints the exact commands for them instead of guessing
#
# After a successful restore, THIS node is the whole cluster: it must be initialised and
# the others must join with an EMPTY /var/lib/etcd.
set -euo pipefail

SNAPSHOT=""
CONFIRM=0
CONFIG="${CONFIG:-$(dirname "$0")/../config/init-config.yaml}"

while [ $# -gt 0 ]; do
  case "$1" in
    --snapshot) SNAPSHOT="$2"; shift 2 ;;
    --config)   CONFIG="$2"; shift 2 ;;
    --confirm)  CONFIRM=1; shift ;;
    -h|--help)  sed -n '2,15p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then printf 'must run as root\n' >&2; exit 2; fi
[ -n "$SNAPSHOT" ] || { printf 'missing --snapshot <file>\n' >&2; exit 2; }
[ -f "$SNAPSHOT" ] || { printf 'snapshot not found: %s\n' "$SNAPSHOT" >&2; exit 2; }
[ "$CONFIRM" -eq 1 ] || { printf 'refusing without --confirm\n' >&2; exit 2; }

PKI=/etc/kubernetes/pki/etcd
ETCD_ID="$(crictl ps -q --name etcd 2>/dev/null | head -1 || true)"

# 1. how many etcd members answer from here? More than one means a live quorum.
printf '== checking for a live quorum\n'
if [ -n "$ETCD_ID" ]; then
  members="$(crictl exec "$ETCD_ID" etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=${PKI}/ca.crt --cert=${PKI}/server.crt --key=${PKI}/server.key \
    member list 2>/dev/null | wc -l || printf '0')"
  printf '  members visible from this host: %s\n' "$members"
  if [ "${members:-0}" -gt 1 ]; then
    printf '\nREFUSING: this etcd is part of a %s-member cluster.\n' "$members" >&2
    printf 'A restore is a whole-control-plane operation:\n' >&2
    printf '  on cp2/cp3:  kubeadm reset -f && sudo rm -rf /var/lib/etcd\n' >&2
    printf 'then re-run here.\n' >&2
    exit 1
  fi
else
  printf '  no etcd running: fine (this is a rebuild)\n'
fi

# 2. verify the snapshot before destroying anything.
printf '== verifying snapshot\n'
DOCKER_ETCD_IMG="${ETCD_IMAGE:-nexus.lab.internal:5001/etcd:3.5.15-0}"
if command -v etcdctl >/dev/null 2>&1; then
  etcdctl snapshot status "$SNAPSHOT" -w table
else
  timeout 120 docker run --rm -v "$(dirname "$SNAPSHOT")":/snap:ro "$DOCKER_ETCD_IMG" \
    etcdctl snapshot status "/snap/$(basename "$SNAPSHOT")" -w table
fi

# 3. from here on it is destructive. State it, then do it.
NAME="$(hostname)"
IP="$(grep -oE 'advertiseAddress: [0-9.]+' "$CONFIG" | head -1 | awk '{print $2}')"
if [ -z "$IP" ]; then
  printf 'could not read advertiseAddress from %s\n' "$CONFIG" >&2; exit 1
fi

printf '\n== this will:\n'
printf '   * kubeadm reset -f (removes /etc/kubernetes, static pods)\n'
printf '   * delete /var/lib/etcd\n'
printf '   * restore %s as a single-member cluster named %s (%s)\n\n' "$SNAPSHOT" "$NAME" "$IP"
printf 'type the node name to continue: '
read -r answer
[ "$answer" = "$NAME" ] || { printf 'aborted\n'; exit 1; }

kubeadm reset -f || true
rm -rf /var/lib/etcd
mkdir -p /var/lib/etcd

printf '== restoring\n'
# The etcd image's etcdctl, with the snapshot bind-mounted: the restore writes a fresh data
# dir, it does not patch the old one.
timeout 1800 docker run --rm \
  -v /var/lib/etcd:/var/lib/etcd \
  -v "$(dirname "$SNAPSHOT")":/snap:ro \
  "$DOCKER_ETCD_IMG" \
  etcdctl snapshot restore "/snap/$(basename "$SNAPSHOT")" \
    --data-dir=/var/lib/etcd \
    --name="$NAME" \
    --initial-cluster="${NAME}=https://${IP}:2380" \
    --initial-advertise-peer-urls="https://${IP}:2380" \
    --initial-cluster-token=etcd-cluster \
    --skip-hash-check=false

printf '  ok data dir restored\n'

printf '== re-initialising the control plane around the restored data\n'
kubeadm init --config "$CONFIG" \
  --ignore-preflight-errors=DirAvailable--var-lib-etcd,Port-6443,Port-10259,Port-10257 \
  --v=2

export KUBECONFIG=/etc/kubernetes/admin.conf
kubectl get nodes
printf '\nThe cluster is a single control plane with the restored state.\n'
printf 'Every other control plane MUST join with an EMPTY /var/lib/etcd, or you get a\n'
printf 'split brain that surfaces days later as "no leader":\n\n'
printf '  on cp2/cp3:  kubeadm reset -f && sudo rm -rf /var/lib/etcd\n'
printf '               ./02-join-control-plane.sh --certificate-key <fresh key>\n\n'
printf 'Workers rejoin too (their kubeconfigs are gone with /etc/kubernetes):\n'
printf '  ./03-join-worker.sh --token <t> --ca-hash <h>\n'
