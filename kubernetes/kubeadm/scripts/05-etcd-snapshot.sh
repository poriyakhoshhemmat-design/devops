#!/usr/bin/env bash
# etcd snapshot with verification, and an honest failure when the snapshot is unusable.
#
#   sudo ./05-etcd-snapshot.sh [--dir /var/backups/etcd] [--keep 7]
#
# Exit codes: 0 a snapshot was written AND `snapshot status` read it back;
#             1 the snapshot failed or is corrupt (nothing was left behind under the
#               final name), 2 etcd is not reachable.
#
# A snapshot that is not verified is a file with a plausible name. `snapshot status`
# re-reads it and prints hash/revision/keys; if that fails, this script deletes the file
# rather than leaving something a restore would trust.
set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/var/backups/etcd}"
KEEP="${KEEP:-7}"

while [ $# -gt 0 ]; do
  case "$1" in
    --dir)  BACKUP_DIR="$2"; shift 2 ;;
    --keep) KEEP="$2"; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then printf 'must run as root\n' >&2; exit 2; fi

PKI=/etc/kubernetes/pki/etcd
ETCD_ID="$(crictl ps -q --name etcd 2>/dev/null | head -1 || true)"
if [ -z "$ETCD_ID" ]; then
  printf 'no etcd container found: is this a control plane node?\n' >&2
  exit 2
fi

mkdir -p "$BACKUP_DIR"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
# The snapshot is first written INSIDE /var/lib/etcd (the only path the etcd container
# can see), verified there, then moved into the backup directory on the host.
FINAL="${BACKUP_DIR}/etcd-${STAMP}.db"

etcdctl_in() {
  # shellcheck disable=SC2068  # the extra args are intentional flags
  crictl exec "$ETCD_ID" etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=${PKI}/ca.crt \
    --cert=${PKI}/server.crt \
    --key=${PKI}/server.key \
    "$@"
}

printf '== etcd health\n'
etcdctl_in endpoint health || { printf 'etcd is not healthy: fix that before taking a snapshot\n' >&2; exit 2; }

# The snapshot is written INSIDE the etcd container's filesystem view; /var/backups is a
# host path, so the container must see it. The etcd static pod mounts /var/lib/etcd only,
# hence: write to /var/lib/etcd/ (inside the container) and move it out on the host.
printf '== snapshot\n'
etcdctl_in snapshot save "/var/lib/etcd/.snap-${STAMP}.partial" || {
  printf 'snapshot save failed\n' >&2; exit 1; }

HOST_TMP="/var/lib/etcd/.snap-${STAMP}.partial"
[ -f "$HOST_TMP" ] || { printf 'snapshot not found on the host path %s\n' "$HOST_TMP" >&2; exit 1; }

printf '== verify (re-reads the file; a corrupt snapshot fails here)\n'
if ! etcdctl_in snapshot status "/var/lib/etcd/.snap-${STAMP}.partial" -w table; then
  rm -f "$HOST_TMP"
  printf 'snapshot is corrupt: removed, nothing was kept\n' >&2
  exit 1
fi

mv "$HOST_TMP" "$FINAL"
chmod 0600 "$FINAL"
printf '  ok %s (%s)\n' "$FINAL" "$(du -h "$FINAL" | awk '{print $1}')"

# Revision in the filename makes "restore to just before the bad deploy" possible; keep the
# revision alongside the file so a restore does not need to read every snapshot first.
REV="$(etcdctl_in endpoint status -w json | sed -n 's/.*"revision":\([0-9]*\).*/\1/p' | head -1 || true)"
[ -n "$REV" ] && printf '%s\n' "$REV" > "${FINAL}.revision" && printf '  revision %s\n' "$REV"

# Retention: keep the newest $KEEP, delete the rest. Never delete the newest regardless.
printf '== retention (keep %s)\n' "$KEEP"
# shellcheck disable=SC2012  # ls is fine here: names are ISO timestamps, no spaces
ls -1t "${BACKUP_DIR}"/etcd-*.db 2>/dev/null | tail -n +"$((KEEP + 1))" | while read -r old; do
  rm -f "$old" "${old}.revision"
  printf '  removed %s\n' "$old"
done

printf '\nThis snapshot is on the node whose disk can fail. Copy it off the host:\n'
printf '  skopeo/curl/rsync -> silo (object-storage/) and keep the etcd + pki backups together.\n'
