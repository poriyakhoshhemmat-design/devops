#!/usr/bin/env bash
# silo-audit.sh — read-only health report for one silo: capacity, drive states,
# heal progress, replication lag, public buckets, quotas, versioning.
#
# Exits 1 if anything is outside its threshold, so cron/CI can use it directly.
#
#   ./silo-audit.sh                 default alias silo-a
#   ALIAS=silo-b ./silo-audit.sh    the other site
#   ./silo-audit.sh --no-replication   skip cross-site checks
set -uo pipefail

ALIAS="${ALIAS:-silo-a}"
CHECK_REPLICATION=1
[ "${1:-}" = "--no-replication" ] && CHECK_REPLICATION=0

CAP_WARN="${CAP_WARN:-75}"
CAP_FAIL="${CAP_FAIL:-85}"
LAG_FAIL_BYTES="${LAG_FAIL_BYTES:-1073741824}"   # 1 GiB pending = lagging

bad=0
warned=0
head_() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
ok()    { printf '  \033[32mok\033[0m   %s\n' "$*"; }
warn()  { printf '  \033[33mwarn\033[0m %s\n' "$*"; warned=$((warned+1)); }
bad_()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; bad=$((bad+1)); }
skip()  { printf '  SKIP: %s\n' "$*"; }

if ! command -v mc >/dev/null 2>&1; then
  echo "SKIP: mc (MinIO client) not installed"
  exit 0
fi
if ! mc alias list "$ALIAS" >/dev/null 2>&1; then
  echo "SKIP: alias $ALIAS is not configured on this host"
  exit 0
fi

head_ "cluster info ($ALIAS)"
info=$(mc admin info "$ALIAS" --json 2>/dev/null) || { echo "  FAIL: cannot query $ALIAS"; exit 1; }

printf '%s' "$info" | python3 -c '
import json, sys

raw = sys.stdin.read().strip()
# `mc admin info --json` is either one object or one per line depending on version
objs = []
for line in raw.splitlines():
    line = line.strip()
    if not line:
        continue
    try:
        objs.append(json.loads(line))
    except json.JSONDecodeError:
        pass

cap_warn = int(sys.argv[1]); cap_fail = int(sys.argv[2])
bad = 0
for o in objs:
    name = o.get("info", {}).get("name") or o.get("name") or "silo"
    info = o.get("info", o)
    servers = info.get("servers") or []
    offline = [s for s in servers if s.get("state") != "online"]
    print(f"  node {name}: {len(servers)} servers, {len(offline)} offline")
    for s in offline:
        print(f"    FAIL {s.get(\"endpoint\", \"?\")} state={s.get(\"state\")}")
        bad = 1

    for d in (info.get("disks") or []):
        if d.get("state") not in (None, "ok", "online", "unformatted"):
            print(f"    FAIL drive {d.get(\"endpoint\", \"?\")} state={d.get(\"state\")}")
            bad = 1

    used = info.get("usage") or {}
    total = info.get("storage") or {}
    if used.get("size") and total.get("size"):
        pct = used["size"] / total["size"] * 100
        print(f"  capacity: {used[\"size\"]/2**40:.1f} TiB used of {total[\"size\"]/2**40:.1f} TiB ({pct:.1f}%)")
        if pct >= cap_fail:
            print("    FAIL capacity above fail threshold")
            bad = 1
        elif pct >= cap_warn:
            print("    WARN capacity above warn threshold")
sys.exit(1 if bad else 0)
' "$CAP_WARN" "$CAP_FAIL" || bad=$((bad+1))

head_ "heal state"
if heal=$(mc admin heal "$ALIAS" --dry-run 2>/dev/null); then
  printf '%s\n' "$heal" | tail -5 | sed 's/^/  /'
  if printf '%s' "$heal" | grep -qiE 'found [1-9][0-9]* (corrupt|missing)'; then
    warn "heal reports corrupt/missing objects - run: mc admin heal -r $ALIAS"
  else
    ok "no corrupt objects reported"
  fi
else
  skip "mc admin heal not available (needs a recent mc)"
fi

head_ "versioning per bucket"
while read -r bucket; do
  [ -n "$bucket" ] || continue
  v=$(mc version info "$ALIAS/$bucket" 2>/dev/null | head -2 | tr '\n' ' ')
  case "$v" in
    *enabled*) ok "$bucket: versioning enabled" ;;
    *suspended*|*disabled*) warn "$bucket: versioning not enabled (replication and delete-recovery need it)" ;;
    *) warn "$bucket: unknown versioning state" ;;
  esac
done < <(mc ls "$ALIAS" 2>/dev/null | awk '{print $NF}' | sed 's|/$||')

head_ "public (anonymous) buckets"
anon=$(for b in $(mc ls "$ALIAS" 2>/dev/null | awk '{print $NF}' | sed 's|/$||'); do
  out=$(mc anonymous get-json "$ALIAS/$b" 2>/dev/null || true)
  if [ -n "$out" ] && [ "$out" != "{}" ] && [ "$out" != "null" ]; then printf '%s ' "$b"; fi
done)
if [ -n "$anon" ]; then bad_ "anonymous access on: $anon"; else ok "no anonymous bucket policies"; fi

head_ "quotas"
while read -r bucket; do
  [ -n "$bucket" ] || continue
  q=$(mc quota info "$ALIAS/$bucket" 2>/dev/null || true)
  [ -n "$q" ] && printf '  %-14s %s\n' "$bucket" "$(printf '%s' "$q" | tail -1)"
done < <(mc ls "$ALIAS" 2>/dev/null | awk '{print $NF}' | sed 's|/$||' | head -10)

if [ "$CHECK_REPLICATION" -eq 1 ]; then
  head_ "site replication"
  if rep=$(mc admin replicate status "$ALIAS" 2>/dev/null); then
    printf '%s\n' "$rep" | sed 's/^/  /'
    # pending size is the only honest RPO number
    pending=$(printf '%s' "$rep" | awk '/Pending/{for(i=1;i<=NF;i++) if ($i ~ /^[0-9]+$/) print $i; exit}')
    if [ -n "${pending:-}" ] && [ "$pending" -gt "$LAG_FAIL_BYTES" ]; then
      bad_ "replication pending ${pending} bytes (> ${LAG_FAIL_BYTES}): stale RPO"
    else
      ok "replication queue within threshold"
    fi
    if printf '%s' "$rep" | grep -qiE 'failed [1-9]'; then
      warn "replication has failed objects - check: mc replicate status $ALIAS/<bucket>"
    fi
  else
    warn "no site replication configured on $ALIAS (or mc lacks the admin API)"
  fi
fi

printf '\n%d failure(s), %d warning(s)\n' "$bad" "$warned"
[ "$bad" -eq 0 ] || exit 1
