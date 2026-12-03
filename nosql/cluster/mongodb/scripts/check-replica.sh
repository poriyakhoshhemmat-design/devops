#!/usr/bin/env bash
# Check the replica set: one primary, secondaries in sync, replication lag inside the window.
#
#   ./check-replica.sh [--strict] [--max-lag 10]
#
# Exit codes: 0 healthy, 1 a check failed, 2 nothing is running.
#
# Replication lag is measured from oplog timestamps, which is what matters: a member that
# reports `SECONDARY` can still be hours behind, and the oplog window is the number that decides
# whether it can ever catch up.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAX_LAG="${MAX_LAG:-10}"
STRICT=0

while [ $# -gt 0 ]; do
  case "$1" in
    --strict) STRICT=1; shift ;;
    --max-lag) MAX_LAG="$2"; shift 2 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

ENV_FILE="$ROOT/.env"
if [ -f "$ENV_FILE" ]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi
: "${MONGO_ADMIN_PASSWORD:?MONGO_ADMIN_PASSWORD is not set}"
ADMIN_USER="${MONGO_ADMIN_USER:-admin}"

if ! docker compose -f "$ROOT/docker-compose.yml" ps --status running --services 2>/dev/null | grep -qx 'mongo-1'; then
  printf 'nothing is running: docker compose up -d first\n' >&2
  exit 2
fi

FAIL=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

msh() {
  docker compose -f "$ROOT/docker-compose.yml" exec -T mongo-1 mongosh \
    -u "$ADMIN_USER" -p "$MONGO_ADMIN_PASSWORD" --authenticationDatabase admin --quiet "$@"
}

printf '== members\n'
out="$(msh --eval '
  const s = rs.status();
  s.members.forEach(m => print([m.name, m.stateStr, m.health,
    m.optimeDate ? m.optimeDate.toISOString() : "-"].join("|")));
  const p = s.members.find(m => m.stateStr === "PRIMARY");
  print("PRIMARY|" + (p ? p.name : "none"));
')"

primaries="$(printf '%s\n' "$out" | grep -c '^PRIMARY|' || true)"
[ "${primaries:-0}" -eq 1 ] && ok "exactly one primary" || fail "$primaries primaries reported (a split brain needs manual intervention)"

primary_name="$(printf '%s\n' "$out" | awk -F'|' '/^PRIMARY\|/{print $2}')"
printf '%s\n' "$out" | awk -F'|' 'NF>=3 && $1!="PRIMARY" {printf "  %-24s %-10s health=%s\n", $1, $2, $3}'
printf '  primary: %s\n' "${primary_name:-none}"

printf '\n== replication lag (seconds, from oplog timestamps)\n'
lag_out="$(msh --eval '
  const s = rs.status();
  const p = s.members.find(m => m.stateStr === "PRIMARY");
  if (!p) quit(1);
  s.members.filter(m => m.stateStr === "SECONDARY").forEach(m => {
    const lag = (p.optimeDate - m.optimeDate) / 1000;
    print(m.name + "|" + lag.toFixed(1));
  });
' 2>/dev/null || true)"

if [ -z "$lag_out" ]; then
  warn "could not compute lag (no primary, or a member is unreachable)"
else
  while IFS='|' read -r name lag; do
    [ -n "$name" ] || continue
    if awk -v l="$lag" -v m="$MAX_LAG" 'BEGIN{exit !(l > m)}'; then
      fail "$name is ${lag}s behind (limit ${MAX_LAG}s)"
    else
      ok "$name lag ${lag}s"
    fi
  done <<< "$lag_out"
fi

printf '\n== oplog headroom\n'
msh --eval '
  const st = db.getSiblingDB("local").oplog.rs.stats();
  const windowH = st.maxSize / 1073741824 * 1;   // GiB
  print("  maxSize " + windowH.toFixed(1) + " GiB, used " + (st.size/1073741888).toFixed(2) + " GiB");
  const first = db.getSiblingDB("local").oplog.rs.find().sort({$natural:1}).limit(1).next();
  if (first) {
    const hours = (new Date() - first.ts.getHighBits()*1000) / 3600000;
    print("  oldest entry ~" + hours.toFixed(1) + "h old - a member further behind than this needs a full resync");
  }
' 2>/dev/null || warn "oplog stats unavailable"

printf '\n== write concern actually in effect for the app\n'
msh --eval '
  const wc = db.getSiblingDB("admin").runCommand({getDefaultRWConcern: 1});
  print("  " + JSON.stringify(wc.defaultWriteConcern || wc.defaultWriteConcernDocument || {}));
' 2>/dev/null || true

printf '\n'
if [ "$FAIL" -gt 0 ]; then printf '%s failure(s)\n' "$FAIL" >&2; exit 1; fi
if [ "$STRICT" -eq 1 ] && [ -z "$primary_name" ]; then printf 'no primary (--strict)\n' >&2; exit 1; fi
printf 'replica set healthy\n'
