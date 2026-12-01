#!/usr/bin/env bash
# Smoke test: fail the pipeline if the deployed endpoint is not actually healthy.
# Usage: scripts/smoke-test.sh <base-url> [attempts] [interval]
set -Eeuo pipefail

url="${1:?base url required}"
attempts="${2:-20}"
interval="${3:-5}"

log() { printf '[smoke] %s\n' "$*"; }

for i in $(seq 1 "$attempts"); do
  code=$(curl -s -o /tmp/smoke.body -w '%{http_code}' --max-time 10 "$url/healthz" || true)
  if [ "$code" = "200" ]; then
    log "healthz ok after $i attempt(s)"
    curl -s --max-time 10 "$url/version" || log "no /version endpoint (optional)"
    exit 0
  fi
  log "attempt $i/$attempts: HTTP ${code:-timeout}"
  sleep "$interval"
done

log "smoke test failed"
head -c 500 /tmp/smoke.body || true
exit 1
