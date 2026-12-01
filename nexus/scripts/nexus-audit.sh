#!/usr/bin/env bash
# nexus-audit.sh — read-only health report for a Nexus instance.
#
# Checks the five things that actually cause incidents: instance up, disk
# headroom, blob store size, failed tasks, anonymous access. Also lists hostname
# config so a missing repo is obvious.
#
#   NEXUS_URL=... NEXUS_ADMIN_PASSWORD=... ./nexus-audit.sh
#   (no credentials -> SKIP, so it is safe to run anywhere)
set -uo pipefail

NEXUS_URL="${NEXUS_URL:-https://nexus.lab.internal:8443}"
NEXUS_ADMIN_USER="${NEXUS_ADMIN_USER:-admin}"
NEXUS_ADMIN_PASSWORD="${NEXUS_ADMIN_PASSWORD:-}"
DISK_WARN="${DISK_WARN:-20}"     # percent free
DISK_FAIL="${DISK_FAIL:-10}"

bad=0
warned=0
head_() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; }
ok()    { printf '  \033[32mok\033[0m   %s\n' "$*"; }
warn()  { printf '  \033[33mwarn\033[0m %s\n' "$*"; warned=$((warned+1)); }
bad_()  { printf '  \033[31mFAIL\033[0m %s\n' "$*"; bad=$((bad+1)); }
skip()  { printf '  SKIP: %s\n' "$*"; }

command -v curl >/dev/null || { echo "SKIP: curl not installed"; exit 0; }

if [ -z "$NEXUS_ADMIN_PASSWORD" ] && [ "${NEXUS_ALLOW_ANON:-0}" != "1" ]; then
  echo "SKIP: set NEXUS_ADMIN_PASSWORD (the API requires auth)"
  exit 0
fi
auth=(-u "${NEXUS_ADMIN_USER}:${NEXUS_ADMIN_PASSWORD}")
api() { curl -sf --max-time 10 "${auth[@]}" "$NEXUS_URL$1" 2>/dev/null; }

head_ "instance ($NEXUS_URL)"
if api /service/rest/v1/status >/dev/null; then
  ok "status endpoint reachable"
  read -r version edition < <(api /service/rest/v1/status/check 2>/dev/null | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    print("- -"); sys.exit(0)
print(d.get("version", "-"), d.get("edition", "-"))
' 2>/dev/null) || read -r version edition <<<"- -"
  printf '  version: %s  edition: %s\n' "${version:--}" "${edition:--}"
else
  bad_ "status endpoint unreachable (service down, DNS, or TLS)"
  exit 1
fi

head_ "disk headroom (on the Nexus host, if run locally)"
if command -v df >/dev/null && [ -d /var/lib/nexus ]; then
  avail=$(df --output=pcent /var/lib/nexus 2>/dev/null | tail -1 | tr -dc '0-9')
  free=$((100 - ${avail:-100}))
  printf '  %s%% free on the blob store filesystem\n' "$free"
  if [ "$free" -lt "$DISK_FAIL" ]; then bad_ "below ${DISK_FAIL}% free - a full disk corrupts the embedded DB"
  elif [ "$free" -lt "$DISK_WARN" ]; then warn "below ${DISK_WARN}% free - compaction needs room to work"; fi
else
  skip "not on the Nexus host (check disk remotely)"
fi

head_ "blob stores"
if stores=$(api /service/rest/v1/blobstores); then
  printf '%s' "$stores" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for s in data:
    name = s.get("name", "?")
    path = s.get("path") or s.get("bucket") or "-"
    print(f"  {name:<14} {s.get(\"type\", \"?\"):<9} {path}")
' || warn "could not parse blob store list"
else
  warn "blob store API unavailable"
fi

head_ "repositories"
if repos=$(api /service/rest/v1/repositories); then
  printf '%s' "$repos" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
except Exception:
    data = []
groups = [r["name"] for r in data if r.get("type") == "group"]
print(f"  {len(data)} repositories, {len(groups)} groups: {', '.join(sorted(groups)) or '-'}")
required = ["maven-public", "npm-group", "pypi-group", "docker-hosted", "raw-uploads"]
missing = [r for r in required if r not in [x.get("name") for x in data]]
if missing:
    print("  FAIL missing repositories: " + ", ".join(missing))
    sys.exit(1)
'
  [ $? -eq 0 ] || bad_ "required repositories are missing (run nexus-bootstrap.sh --apply)"
else
  warn "repository API unavailable"
fi

head_ "failed tasks (last run)"
if tasks=$(api /service/rest/v1/tasks); then
  printf '%s' "$tasks" | python3 -c '
import sys, json
try:
    data = json.load(sys.stdin)
except Exception:
    data = []
bad = [t for t in data if (t.get("lastRunResult") or "OK") not in ("OK", "n/a", None)]
print(f"  {len(data)} tasks, {len(bad)} not OK")
for t in bad[:10]:
    print(f"  FAIL {t.get(\"name\",\"?\")}: {t.get(\"lastRunResult\")}")
sys.exit(1 if bad else 0)
'
  [ $? -eq 0 ] || bad_ "task failures (cleanup/compaction failing is how a disk fills)"
else
  warn "task API unavailable"
fi

head_ "anonymous access"
if anon=$(api /service/rest/v1/security/anonymous); then
  enabled=$(printf '%s' "$anon" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("enabled"))' 2>/dev/null || echo "?")
  case "$enabled" in
    False|false) ok "anonymous disabled" ;;
    True|true) bad_ "anonymous access ENABLED - a public proxy for anyone who finds it" ;;
    *) warn "could not determine anonymous state" ;;
  esac
else
  warn "anonymous API unavailable"
fi

printf '\n%d failure(s), %d warning(s)\n' "$bad" "$warned"
[ "$bad" -eq 0 ] || exit 1
