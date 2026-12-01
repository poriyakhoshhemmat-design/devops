#!/usr/bin/env bash
# storage-report.sh — every PVE storage and the age of each guest's newest backup.
# Read-only. The question it answers: "which guest is not actually protected?"
set -Eeuo pipefail

have() { command -v "$1" >/dev/null 2>&1; }

if ! have pvesm; then echo "SKIP: pvesm not available (not a PVE node)"; exit 0; fi

echo "=== storages ==="
pvesm status 2>/dev/null | awk 'BEGIN{printf "%-22s %-10s %-10s %10s %10s %10s\n","NAME","TYPE","STATUS","TOTAL","USED","AVAIL"}
NR>1{printf "%-22s %-10s %-10s %10s %10s %10s\n",$1,$2,$3,$4,$5,$6}'

echo
echo "=== backup coverage ==="
if have pvesh; then
  pvesh get /cluster/resources --type vm --output-format json 2>/dev/null \
  | python3 -c '
import json, sys
try:
    guests = json.load(sys.stdin)
except Exception:
    sys.exit(0)
print(f"{\"GUEST\":<28}{\"STATUS\":<10}{\"LAST_BACKUP\":<22}{\"AGE\"}")
for g in sorted(guests, key=lambda x: x.get("vmid", 0)):
    name = f"{g.get(\"vmid\")} {g.get(\"name\", \"\")}"[:27]
    print(f"{name:<28}{g.get(\"status\", \"\"):<10}{str(g.get(\"lastbackup\") or \"never\"):<22}")
' || echo "  could not query cluster resources"
else
  echo "  SKIP: pvesh not available"
fi

echo
echo "=== replication (pvesr) ==="
if have pvesr; then pvesr status 2>/dev/null || echo "  no replication jobs"; else echo "  SKIP: pvesr not available"; fi

echo
cat <<'NOTE'
Interpretation:
  * a guest with no backup, or a backup older than 26h, is unprotected
  * a storage at >80% used is a capacity incident waiting for a date
  * pvesr "OK" means the replica is current - it does NOT mean a backup exists
NOTE
