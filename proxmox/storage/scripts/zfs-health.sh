#!/usr/bin/env bash
# zfs-health.sh — pool state, capacity, scrub age, resilver, error counters.
# Read-only; exits 1 when a pool is not ONLINE or has errors.
set -Eeuo pipefail

command -v zpool >/dev/null || { echo "SKIP: zfs not installed"; exit 0; }

bad=0
pools=$(zpool list -H -o name 2>/dev/null || true)
[ -n "$pools" ] || { echo "SKIP: no zpools imported"; exit 0; }

printf '%-18s %-8s %8s %8s %6s %-6s %-12s\n' POOL STATE SIZE ALLOC CAP FRAG LAST_SCRUB
for p in $pools; do
  state=$(zpool list -H -o health "$p")
  size=$(zpool list -H -o size "$p")
  alloc=$(zpool list -H -o allocated "$p")
  cap=$(zpool list -H -o capacity "$p")
  frag=$(zpool list -H -o fragmentation "$p")
  scrub=$(zpool status "$p" | awk '/scan:/{sub(/^ *scan: */,""); print; exit}' | cut -c1-24)
  printf '%-18s %-8s %8s %8s %6s %-6s %-30s\n' "$p" "$state" "$size" "$alloc" "$cap" "$frag" "${scrub:-never}"

  [ "$state" = "ONLINE" ] || { echo "  FAIL: $p is $state"; bad=1; }

  # capacity guard: ZFS degrades badly past 90% and is brutal at 95%+
  capn=${cap%\%}
  if [ "$capn" -ge 90 ]; then echo "  FAIL: $p at ${cap} - free space now"; bad=1
  elif [ "$capn" -ge 80 ]; then echo "  WARN: $p at ${cap} - plan capacity"; bad=1; fi

  # checksum/data errors ever seen
  if zpool status -x "$p" | grep -qi 'errors:'; then
    errs=$(zpool status -x "$p" | grep -i 'errors:' | head -1)
    case "$errs" in
      *"No known data errors"*) : ;;
      *) echo "  FAIL: $p -> $errs"; bad=1 ;;
    esac
  fi

  # resilver in progress?
  if zpool status "$p" | grep -q 'resilver in progress'; then
    echo "  WARN: $p resilvering - expect degraded I/O until it finishes"
    bad=1
  fi

  # snapshots pinning space (top 3)
  snaps=$(zfs list -H -t snapshot -o name,used -s used -d 1 2>/dev/null | tail -3 | awk '{printf "%s(%s) ", $1, $2}')
  [ -n "$snaps" ] && echo "  snaps: $snaps"
done

exit "$bad"
