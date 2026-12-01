#!/usr/bin/env bash
# ceph-health.sh — one-line-per-check Ceph health for dashboards and humans.
# Read-only. Exit 1 if anything needs attention.
set -Eeuo pipefail

command -v ceph >/dev/null || { echo "SKIP: ceph CLI not installed"; exit 0; }

json=$(ceph -s --format json 2>/dev/null) || { echo "FAIL: ceph -s failed (cluster unreachable)"; exit 1; }

python3 - "$json" <<'PY'
import json, sys

d = json.loads(sys.argv[1])
health = (d.get("health") or {}).get("status", "UNKNOWN")
checks = (d.get("health") or {}).get("checks", {}) or {}

osdmap = d.get("osdmap") or {}
pgmap = d.get("pgmap") or {}
df = pgmap.get("data_bytes", 0)
avail = pgmap.get("available_bytes", 0)
used_pct = (df / (df + avail) * 100) if (df + avail) else 0.0

bad = 0
print(f"health:            {health}")
if health != "HEALTH_OK":
    bad = 1
    for name, c in checks.items():
        print(f"  - {name}: {c.get('summary', {}).get('message', '')[:120]}")

print(f"mons:              {osdmap.get('num_mons', '?')}  quorum: {'yes' if d.get('quorum') else 'no'}")
if not d.get("quorum"):
    bad = 1

print(f"osds:              {osdmap.get('num_up_osds', '?')} up / {osdmap.get('num_in_osds', '?')} in "
      f"of {osdmap.get('num_osds', '?')}")
if osdmap.get("num_up_osds", 0) != osdmap.get("num_osds", 0):
    bad = 1

print(f"pgs:               {pgmap.get('num_pg', '?')} total, "
      f"degraded {pgmap.get('degraded_objects', 0)} objects")
if pgmap.get("degraded_objects", 0):
    print("  PGs are recovering: throttle with osd_max_backfills if guest I/O suffers")
    bad = 1

print(f"capacity:          {used_pct:.1f}% used, {avail / 2**30:.0f} GiB available")
if used_pct >= 90:
    print("  CRITICAL: at full_ratio the cluster goes read-only")
    bad = 1
elif used_pct >= 80:
    print("  WARN: above 80% - plan capacity now")
    bad = 1

# Scrub age: 'HEALTH_WARN' already covers it, but print the last deep scrub.
print("scrub:             see 'ceph osd pool ls detail | grep deep_scrub'")

sys.exit(1 if bad else 0)
PY
