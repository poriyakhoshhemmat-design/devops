#!/usr/bin/env bash
# Check the Sentinel topology: is there exactly one primary, are both replicas in sync, do all
# three sentinels agree on who the master is?
#
#   ./check-redis-ha.sh [--strict]
#
# Exit codes: 0 healthy, 1 a check failed, 2 nothing is running (which is not a pass).
#
# This is the script to run after a failover, and the one to run before you believe a dashboard.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STRICT=0
[ "${1:-}" = "--strict" ] && STRICT=1

ENV_FILE="$ROOT/.env"
if [ -f "$ENV_FILE" ]; then
  # shellcheck source=/dev/null
  set -a
  # shellcheck source=/dev/null
  . "$ENV_FILE"
  set +a
fi
: "${REDIS_PASSWORD:?REDIS_PASSWORD is not set}"

cd "$ROOT"
if ! docker compose ps --status running --services 2>/dev/null | grep -q '^redis-0$'; then
  printf 'nothing is running: docker compose up -d first\n' >&2
  exit 2
fi

FAIL=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; FAIL=$((FAIL + 1)); }

cli() { docker compose exec -T "$1" redis-cli --no-auth-warning -a "$REDIS_PASSWORD" "${@:2}"; }
sent() { docker compose exec -T "$1" redis-cli -p 26379 "${@:2}"; }

printf '== roles\n'
primary=""
for n in redis-0 redis-1 redis-2; do
  role="$(cli "$n" info replication 2>/dev/null | awk -F: '/^role:/{print $2}' | tr -d '\r')"
  case "$role" in
    master) ok "$n is primary"; [ -z "$primary" ] && primary="$n" || fail "two primaries: $primary and $n (split brain)";;
    slave)  lag="$(cli "$n" info replication | awk -F: '/master_link_status|slave_repl_offset|master_last_io_seconds_ago/ {print $1"="$2}' | tr -d '\r' | paste -sd' ' -)"
            case "$lag" in *master_link_status=up*) ok "$n replica, link up ($lag)";;
                           *) fail "$n replica, link DOWN ($lag)";; esac;;
    *)      fail "$n returned role '$role'";;
  esac
done
[ -n "$primary" ] || fail "no primary anywhere"

printf '\n== sentinel agreement\n'
master_addrs=""
for s in sentinel-0 sentinel-1 sentinel-2; do
  addr="$(sent "$s" sentinel get-master-addr-by-name mymaster 2>/dev/null | paste -sd: - | tr -d '\r')"
  if [ -z "$addr" ]; then
    fail "$s did not answer get-master-addr-by-name"
  else
    ok "$s says master is $addr"
    master_addrs="${master_addrs}${addr}\n"
  fi
done
distinct="$(printf '%b' "$master_addrs" | sort -u | grep -c . || true)"
if [ "${distinct:-0}" -gt 1 ]; then
  fail "sentinels disagree on the master ($distinct different answers) - a failover or split brain is in progress"
fi

printf '\n== sentinel health\n'
for s in sentinel-0 sentinel-1 sentinel-2; do
  flags="$(sent "$s" sentinel master mymaster 2>/dev/null | paste -sd' ' - | tr -d '\r' | cut -c1-120)"
  quorum="$(sent "$s" sentinel master mymaster 2>/dev/null | grep -A1 '^quorum$' | tail -1 | tr -d '\r')"
  printf '  %s quorum=%s\n' "$s" "${quorum:-?}"
  printf '    %s\n' "${flags:-no answer}"
done

printf '\n== replication from the primary point of view\n'
if [ -n "$primary" ]; then
  cli "$primary" info replication | awk -F: '/connected_slaves|slave[0-9]+:ip|slave[0-9]+:state|slave[0-9]+:offset/ {print "  " $1 "=" $2}' | tr -d '\r'
fi

printf '\n'
if [ "$FAIL" -gt 0 ]; then
  printf '%s failure(s)\n' "$FAIL" >&2; exit 1
fi
if [ "$STRICT" -eq 1 ] && [ -z "$primary" ]; then
  printf 'no primary - failing because --strict\n' >&2; exit 1
fi
printf 'topology healthy\n'
