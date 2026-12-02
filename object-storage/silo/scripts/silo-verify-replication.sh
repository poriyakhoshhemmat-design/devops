#!/usr/bin/env bash
# silo-verify-replication.sh — sample objects and prove site B has the same bytes.
#
# Replication is asynchronous and "enabled" is not "caught up". This walks a
# sample of keys on site A and compares size + ETag with site B, reporting:
#   missing  -> site B never received it (lag, or a policy rejecting the write)
#   mismatch -> different content under the same key (should be impossible: ETag
#               is content-derived for single-part objects, so this is corruption
#               or a divergent write)
#
#   ./silo-verify-replication.sh --bucket pg-backups --samples 50
#   ./silo-verify-replication.sh --bucket logs --prefix 2026/12/ --samples 20
set -Eeuo pipefail

A="${ALIAS_A:-silo-a}"
B="${ALIAS_B:-silo-b}"
BUCKET=""
PREFIX=""
SAMPLES="${SAMPLES:-25}"

while [ $# -gt 0 ]; do
  case "$1" in
    --bucket) BUCKET="${2:-}"; shift 2 ;;
    --prefix) PREFIX="${2:-}"; shift 2 ;;
    --samples) SAMPLES="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

die() { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }
command -v mc >/dev/null || die "mc not installed"
for alias in "$A" "$B"; do
  mc alias list "$alias" >/dev/null 2>&1 || die "alias $alias is not configured"
done

if [ -z "$BUCKET" ]; then
  echo "buckets on $A:"; mc ls "$A" | awk '{print "  "$NF}' | sed 's|/$||'
  die "pass --bucket <name>"
fi
mc ls "$A/$BUCKET" >/dev/null 2>&1 || die "bucket $BUCKET does not exist on $A"

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

echo "sampling up to $SAMPLES objects from $A/$BUCKET${PREFIX:+/$PREFIX}"
# deterministic sample: first N keys, sorted, so repeated runs compare the same set
mc ls --recursive --json "$A/$BUCKET${PREFIX:+/$PREFIX}" 2>/dev/null \
  | python3 -c '
import json, sys
keys = []
for line in sys.stdin:
    try:
        d = json.loads(line)
    except json.JSONDecodeError:
        continue
    if d.get("type") == "file" or d.get("key"):
        key = d.get("key")
        if key:
            keys.append((key, d.get("size", 0)))
keys.sort()
for k, s in keys[: int(sys.argv[1])]:
    print(f"{k}\t{s}")
' "$SAMPLES" > "$work/sample.tsv"

total=$(wc -l < "$work/sample.tsv")
[ "$total" -gt 0 ] || die "no objects found under $BUCKET${PREFIX:+/$PREFIX} (is the bucket empty?)"

missing=0
mismatch=0
identical=0

printf '\n%-60s %-10s %s\n' KEY RESULT DETAIL
# `size` is read to keep the TSV columns aligned; mc stat is the authority.
# shellcheck disable=SC2034
while IFS=$'\t' read -r key size; do
  [ -n "$key" ] || continue
  # ETag/size via mc stat --json on both sides
  a_json=$(mc stat --json "$A/$BUCKET/$key" 2>/dev/null || true)
  b_json=$(mc stat --json "$B/$BUCKET/$key" 2>/dev/null || true)

  if [ -z "$b_json" ]; then
    missing=$((missing + 1))
    printf '%-60s %-10s missing on %s\n' "$key" "MISSING" "$B"
    continue
  fi

  read -r a_size a_etag <<<"$(printf '%s' "$a_json" | python3 -c '
import json, sys
raw = sys.stdin.read().strip()
for line in raw.splitlines() or [raw]:
    try:
        d = json.loads(line)
    except json.JSONDecodeError:
        continue
    print(d.get("size", 0), (d.get("etag") or "").strip("\""))
    break
')"
  read -r b_size b_etag <<<"$(printf '%s' "$b_json" | python3 -c '
import json, sys
raw = sys.stdin.read().strip()
for line in raw.splitlines() or [raw]:
    try:
        d = json.loads(line)
    except json.JSONDecodeError:
        continue
    print(d.get("size", 0), (d.get("etag") or "").strip("\""))
    break
')"

  if [ "${a_size:-0}" != "${b_size:-0}" ]; then
    mismatch=$((mismatch + 1))
    printf '%-60s %-10s size %s vs %s\n' "$key" "MISMATCH" "${a_size:-?}" "${b_size:-?}"
  elif [ -n "${a_etag:-}" ] && [ -n "${b_etag:-}" ] && [ "$a_etag" != "$b_etag" ]; then
    mismatch=$((mismatch + 1))
    printf '%-60s %-10s etag %s vs %s\n' "$key" "MISMATCH" "${a_etag:0:12}" "${b_etag:0:12}"
  else
    identical=$((identical + 1))
    printf '%-60s %-10s %s bytes\n' "$key" "ok" "$b_size"
  fi
done < "$work/sample.tsv"

printf '\nchecked %d object(s): %d identical, %d missing, %d mismatched\n' \
  "$total" "$identical" "$missing" "$mismatch"

cat <<'NOTE'

interpretation:
  missing  is expected only while the initial sync is still running - check
           `mc admin replicate status`; a permanent miss means the target rejects
           the object (policy, size, retention) and it will never replicate.
  mismatch means the same key has different bytes at the two sites: a divergent
           write, or storage corruption. Investigate before trusting either copy.

NOTE

[ "$missing" -eq 0 ] && [ "$mismatch" -eq 0 ] || exit 1
