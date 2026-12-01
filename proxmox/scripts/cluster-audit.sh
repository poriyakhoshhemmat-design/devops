#!/usr/bin/env bash
# cluster-audit.sh — read-only health report for a Proxmox VE + Ceph + PBS setup.
#
# Safe to run any time: it never sets a flag, never scrubs, never restarts.
# Every section degrades to SKIP when a tool is missing (it also runs on a
# workstation that has none of the tooling, printing what it would check).
#
#   ./cluster-audit.sh              full report
#   ./cluster-audit.sh --remote     also check the second site over the tunnel
set -uo pipefail

REMOTE=""
[ "${1:-}" = "--remote" ] && REMOTE="1"

section() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
note()    { printf '  %s\n' "$*"; }
have()    { command -v "$1" >/dev/null 2>&1; }
skip()    { printf '  SKIP: %s not installed\n' "$*"; }

section "identity"
note "host: $(hostname)  date: $(date -Is)"
if [ -r /etc/os-release ]; then . /etc/os-release; note "os: ${PRETTY_NAME}"; fi
if have pveversion; then note "pve: $(pveversion | head -1)"; else skip pveversion; fi
note "kernel: $(uname -r)"
note "uptime: $(cut -d. -f1 /proc/uptime)s  load: $(cut -d' ' -f1-3 /proc/loadavg)"

section "cluster and quorum"
if have pvecm; then
  pvecm status 2>/dev/null | grep -E 'Nodes|Votes|Quorate|Expected|Flags|Version' | sed 's/^/  /' || skip "pvecm status"
  note ""
  note "members:"
  pvecm nodes 2>/dev/null | sed 's/^/  /' | tail -n +2
else
  skip pvecm
fi

section "corosync links"
if have corosync-cfgtool; then
  corosync-cfgtool -n 2>/dev/null | sed 's/^/  /'
  note ""
  note "ring latency / loss:"
  corosync-cfgtool -s 2>/dev/null | grep -E 'RING|status|node|link' | sed 's/^/  /'
else
  skip corosync-cfgtool
fi

section "ceph"
if have ceph; then
  ceph -s 2>/dev/null | sed -n '1,16p' | sed 's/^/  /'
  note ""
  note "health detail:"
  ceph health detail 2>/dev/null | head -10 | sed 's/^/  /'
  note ""
  note "capacity:"
  ceph df 2>/dev/null | sed -n '1,12p' | sed 's/^/  /'
  note ""
  note "slow ops:"
  ceph health detail 2>/dev/null | grep -i 'slow ops' | sed 's/^/  /' || note "  none reported"
else
  skip ceph
fi

section "storages"
if have pvesm; then
  pvesm status 2>/dev/null | sed 's/^/  /'
else
  skip pvesm
fi
if have zpool; then
  note ""
  note "zfs pools:"
  zpool list -o name,size,allocated,capacity,fragmentation,health 2>/dev/null | sed 's/^/  /'
  note ""
  note "scrub state:"
  zpool status -x 2>/dev/null | grep -E 'pool|scan|scrub|resilver|errors' | sed 's/^/  /'
else
  skip zpool
fi

section "ha"
if have ha-manager; then
  ha-manager status 2>/dev/null | head -20 | sed 's/^/  /'
  note ""
  note "watchdogs:"
  for wd in /sys/class/watchdog/*/state; do
    [ -e "$wd" ] && note "  ${wd}: $(cat "$wd")"
  done
else
  skip ha-manager
fi

section "backups (newest per guest)"
if have pvesh; then
  # PBS snapshots are the ground truth; this lists PVE's view of backup storage.
  pvesh get /nodes/localhost/storage --output-format json 2>/dev/null \
    | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin)
except Exception:
    sys.exit(0)
for s in d:
    if "backup" in (s.get("content") or "") and s.get("active"):
        print(f"  {s[\"storage\"]}: {s.get(\"type\")} avail={s.get(\"avail\",0)//2**30}GiB used={s.get(\"used\",0)//2**30}GiB")
' || skip "pvesh storage query"
else
  skip pvesh
fi
if have proxmox-backup-manager; then
  note ""
  note "pbs datastores:"
  proxmox-backup-manager datastore list --output-format json 2>/dev/null \
    | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin)
except Exception:
    sys.exit(0)
for ds in d:
    st=ds.get("status") or {}
    print(f"  {ds[\"name\"]}: {st.get(\"used\",0)//2**30}GiB used of {st.get(\"total\",0)//2**30}GiB")
' || skip "pbs datastore list"
else
  skip proxmox-backup-manager
fi

section "network sanity"
note "bonds:"
for b in /proc/net/bonding/bond*; do
  [ -e "$b" ] || continue
  note "  ${b##*/}: $(grep -c 'Slave Interface' "$b") slaves, mode $(grep -m1 'Bonding Mode' "$b" | cut -d: -f2- | xargs)"
done
note "bridges: $(ls -d /sys/class/net/vmbr* 2>/dev/null | wc -l) present"
note "default route: $(ip route show default 2>/dev/null | head -1)"

if [ -n "$REMOTE" ]; then
  section "second site (over the tunnel)"
  if have wg; then wg show 2>/dev/null | sed 's/^/  /'; else skip wg; fi
  note "tunnel MTU test (1420 - 28 payload):"
  ping -M "do" -s 1392 -c2 -W2 10.99.0.2 >/dev/null 2>&1 \
    && note "  tunnel MTU ok" || note "  tunnel MTU test failed (expected if no tunnel on this host)"
fi

printf '\nreport complete - nothing above changed any state\n'
