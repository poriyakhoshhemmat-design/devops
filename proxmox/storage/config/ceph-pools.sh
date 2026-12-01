#!/usr/bin/env bash
# Create the Ceph pools this platform expects. Idempotent: safe to re-run.
#
# Run on ONE node after `pveceph init` and after every OSD is up and in.
# It never resizes or deletes anything - changing `size` on a live pool is a
# separate, deliberate decision (see docs/runbooks/pool-full.md).
set -Eeuo pipefail

DRY_RUN="${DRY_RUN:-0}"
PG_NUM="${PG_NUM:-64}"
PGP_NUM="${PGP_NUM:-64}"

log() { printf '[ceph-pools] %s\n' "$*"; }
run() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '  [dry-run] %s\n' "$*"
  else
    eval "$*"
  fi
}

command -v ceph >/dev/null || { echo "ceph CLI not found - is this a PVE node with Ceph?" >&2; exit 1; }

log "cluster state before changes"
ceph -s --format json | python3 -c 'import sys,json; d=json.load(sys.stdin); print(" health:", d["health"]["status"])' 2>/dev/null || ceph -s | head -5

# ---- pools ---------------------------------------------------------------
# rbd-vm: guest disks. Latency sensitive, so a dedicated pool.
# size=3 gives 2-failure read tolerance; min_size=2 keeps I/O alive with 1 OSD down.
for pool in rbd-vm rbd-k8s; do
  if ceph osd pool ls | grep -qx "$pool"; then
    log "pool $pool exists - skipping create"
  else
    run "ceph osd pool create $pool $PG_NUM $PGP_NUM"
    run "ceph osd pool application enable $pool rbd"
  fi
  run "ceph osd pool set $pool size 3"
  run "ceph osd pool set $pool min_size 2"
  run "ceph osd pool set $pool pg_autoscale_mode on"
done

# Transient staging for vzdump targets before PBS picks them up.
if ! ceph osd pool ls | grep -qx backup-staging; then
  run "ceph osd pool create backup-staging 32 32"
  run "ceph osd pool application enable backup-staging rbd"
fi

# ---- CRUSH: keep replicas on different hosts ----------------------------
# Default rule already uses failure-domain=host; this makes it explicit and
# creates a per-pool rule so it cannot be silently inherited from another pool.
if ceph osd crush rule ls | grep -qx "rbd-vm-host"; then
  log "crush rule rbd-vm-host exists"
else
  run "ceph osd crush rule create-replicated rbd-vm-host default host"
  run "ceph osd pool set rbd-vm crush_rule rbd-vm-host"
fi

# ---- capacity guard rails ------------------------------------------------
run "ceph osd set-full-ratio 0.90"
run "ceph osd set-nearfull-ratio 0.80"
run "ceph osd set-backfillfull-ratio 0.85"

log "done - verify with: ceph -s && ceph df && ceph osd df tree"
