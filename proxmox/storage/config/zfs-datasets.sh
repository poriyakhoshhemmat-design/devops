#!/usr/bin/env bash
# Create the ZFS dataset layout for a PVE node's local storage. Idempotent.
#
# Assumes the pool exists (see docs/zfs.md for the zpool create line - that part
# is destructive and deliberately NOT automated here).
#
# Usage: ./zfs-datasets.sh [pool]     default pool: tank
set -Eeuo pipefail

POOL="${1:-tank}"
DRY_RUN="${DRY_RUN:-0}"
log() { printf '[zfs-datasets] %s\n' "$*"; }

command -v zfs >/dev/null || { echo "zfs not found" >&2; exit 1; }
zpool list -H -o name "$POOL" >/dev/null 2>&1 || {
  echo "pool $POOL does not exist - create it first (docs/zfs.md)" >&2; exit 1; }

# dataset|property|value ... kept explicit so the reasoning is readable
set_prop() {
  local ds="$1" prop="$2" val="$3"
  local current
  current=$(zfs get -H -o value "$prop" "$ds")
  if [ "$current" = "$val" ]; then
    log "$ds $prop already $val"
  else
    if [ "$DRY_RUN" = "1" ]; then
      printf '  [dry-run] zfs set %s=%s %s (was %s)\n' "$prop" "$val" "$ds" "$current"
    else
      zfs set "$prop=$val" "$ds"
      log "$ds $prop: $current -> $val"
    fi
  fi
}

ensure_ds() {
  local ds="$1"
  if zfs list -H -o name "$ds" >/dev/null 2>&1; then
    log "$ds exists"
  elif [ "$DRY_RUN" = "1" ]; then
    printf '  [dry-run] zfs create %s\n' "$ds"
  else
    zfs create "$ds"
    log "created $ds"
  fi
}

# ---- VM disk zvols: 16k blocks, lz4, no atime ----------------------------
ensure_ds "$POOL/vm-disks"
set_prop "$POOL/vm-disks" volblocksize 16k      # PVE's balanced default
set_prop "$POOL/vm-disks" compression lz4       # ~1.5-2.5x on VM images, cheap CPU
set_prop "$POOL/vm-disks" atime off
set_prop "$POOL/vm-disks" xattr sa              # inode xattrs, required for ACLs
set_prop "$POOL/vm-disks" sync standard         # 'always' doubles fsync latency

# ---- container rootfs: many small files ---------------------------------
ensure_ds "$POOL/ct"
set_prop "$POOL/ct" recordsize 128k
set_prop "$POOL/ct" compression lz4

# ---- ISO and templates: large sequential reads --------------------------
ensure_ds "$POOL/iso"
set_prop "$POOL/iso" recordsize 1M
set_prop "$POOL/iso" compression zstd

# ---- local backup staging: streamed writes, scratch space ---------------
ensure_ds "$POOL/backup"
set_prop "$POOL/backup" recordsize 1M
set_prop "$POOL/backup" compression zstd
set_prop "$POOL/backup" quota 500G              # stop a runaway dump filling the pool

# ---- deduplication is a trap on a hypervisor ---------------------------
set_prop "$POOL" dedup off

# ---- periodic trim so thin space is actually reclaimed -----------------
if zpool get -H -o value autotrim "$POOL" | grep -qx off; then
  if [ "$DRY_RUN" = "1" ]; then
    echo "  [dry-run] zpool set autotrim=on $POOL"
  else
    zpool set autotrim=on "$POOL"
    log "autotrim enabled on $POOL"
  fi
fi

log "done - verify with: zfs list -o name,used,compressratio,mountpoint"
