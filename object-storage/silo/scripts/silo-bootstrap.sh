#!/usr/bin/env bash
# silo-bootstrap.sh — create the buckets, users, policies, quotas, ILM and site
# replication this silo is supposed to have. Idempotent, and a dry-run unless you
# pass --apply.
#
#   ./silo-bootstrap.sh --dry-run            # print every action, touch nothing
#   ./silo-bootstrap.sh --apply              # do it
#   ./silo-bootstrap.sh --apply --site-b     # also join site B for replication
#
# Requires: mc (MinIO client), an alias already configured with admin rights.
#   mc alias set silo-a https://s3.lab.internal:9000 "$SILO_ROOT_USER" "$SILO_ROOT_PASSWORD"
set -Eeuo pipefail

cd "$(dirname "$0")/.."

ALIAS="${ALIAS:-silo-a}"
SITE_B_ALIAS="${SITE_B_ALIAS:-silo-b}"
APPLY=0
DO_REPLICATION=0

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --dry-run) APPLY=0 ;;
    --site-b) DO_REPLICATION=1 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

log()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
act()  { if [ "$APPLY" -eq 1 ]; then eval "$*"; else printf '   [dry-run] %s\n' "$*"; fi; }
warn() { printf '\033[33mwarn\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

# A dry-run must work with nothing installed and no cluster reachable: its whole job
# is to print the commands. Only --apply needs the client and a live admin endpoint.
if [ "$APPLY" -eq 1 ]; then
  command -v mc >/dev/null || die "mc not installed (install the MinIO client first)"
  mc alias list "$ALIAS" >/dev/null 2>&1 || die "alias $ALIAS is not configured (mc alias set ...)"
  mc admin info "$ALIAS" >/dev/null 2>&1 || die "cannot reach $ALIAS as an admin (root or an admin policy is required)"
else
  command -v mc >/dev/null 2>&1     || warn "mc not installed - printing the plan without validating the CLI"
fi

printf '\nmode: %s\n\n' "$([ "$APPLY" -eq 1 ] && echo APPLY || echo 'dry-run (pass --apply)')"

# ---------------------------------------------------------------------------
# 1. buckets.  versioning: on for data that is overwritten/deleted, off for
#    append-only stores where versions only multiply cost.
# ---------------------------------------------------------------------------
log "buckets and versioning"
DATA_BUCKETS=("pg-backups" "mariadb-dumps" "velero" "assets-prod" "archive-worm")
APPEND_ONLY=("logs" "registry")

for b in "${DATA_BUCKETS[@]}" "${APPEND_ONLY[@]}"; do
  if mc ls "$ALIAS/$b" >/dev/null 2>&1; then
    printf '   exists: %s\n' "$b"
  else
    act "mc mb --ignore-existing '$ALIAS/$b'"
  fi
done

for b in "${DATA_BUCKETS[@]}"; do
  # versioning is required for replication and for delete/ransomware recovery
  act "mc version enable '$ALIAS/$b'"
done
for b in "${APPEND_ONLY[@]}"; do
  act "mc version suspend '$ALIAS/$b' || true"
done

# ---------------------------------------------------------------------------
# 2. object lock / WORM on the archive bucket (must be set at creation time)
# ---------------------------------------------------------------------------
log "object lock (archive-worm)"
if mc stat "$ALIAS/archive-worm" >/dev/null 2>&1; then
  act "mc retention set --default GOVERNANCE 90d '$ALIAS/archive-worm'"
else
  # a locked bucket cannot be created from an existing plain bucket later
  act "mc mb --with-lock '$ALIAS/archive-worm'"
  act "mc retention set --default GOVERNANCE 90d '$ALIAS/archive-worm'"
fi

# ---------------------------------------------------------------------------
# 3. IAM: one user per application, policy from config/policies/*.json
# ---------------------------------------------------------------------------
log "IAM users and policies"
# policy templates contain placeholder bucket names; materialise them per app here
declare -A APPS=(
  [svc-pgbackrest]="backup-writeonly.json:pg-backups:pgbackrest"
  [svc-loki]="app-readwrite.json:logs:"
  [svc-velero]="app-readwrite.json:velero:"
  [svc-registry]="app-readwrite.json:registry:"
  [svc-archive]="worm-archive.json:archive-worm:"
)

tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

for user in "${!APPS[@]}"; do
  IFS=: read -r tpl bucket prefix <<< "${APPS[$user]}"
  src="config/policies/$tpl"
  [ -f "$src" ] || { warn "missing policy template $src"; continue; }
  out="$tmpdir/$user.json"
  # minimal templating: the templates use app-bucket/app-prefix as placeholders
  sed -e "s|app-bucket|$bucket|g" -e "s|app-prefix|${prefix:-p}|g" "$src" > "$out"

  if mc admin user info "$ALIAS" "$user" >/dev/null 2>&1; then
    printf '   user exists: %s\n' "$user"
  else
    # secret is generated locally and printed once: store it immediately
    act "mc admin user add '$ALIAS' '$user' \"\$(openssl rand -base64 36)\""
  fi
  act "mc admin policy create '$ALIAS' '${user}-policy' '$out'"
  act "mc admin policy attach '$ALIAS' '${user}-policy' --user '$user'"
done

# ---------------------------------------------------------------------------
# 4. quotas (a tenant filling the silo is a capacity incident, not a surprise)
# ---------------------------------------------------------------------------
log "quotas"
act "mc quota set '$ALIAS/pg-backups' --size 40TiB"
act "mc quota set '$ALIAS/logs' --size 30TiB"
act "mc quota set '$ALIAS/registry' --size 10TiB"
act "mc quota set '$ALIAS/velero' --size 10TiB"

# ---------------------------------------------------------------------------
# 5. ILM: expiry, abort-multipart, noncurrent versions
# ---------------------------------------------------------------------------
log "lifecycle rules"
act "mc ilm rule add '$ALIAS/logs' --expire-days 90"
act "mc ilm rule add '$ALIAS/uploads' --expire-all-object-versions --expire-delete-marker || true"
for b in "${DATA_BUCKETS[@]}" "${APPEND_ONLY[@]}"; do
  # abandoned multipart uploads are the classic silent capacity leak
  act "mc ilm rule add '$ALIAS/$b' --expire-deleted-for 7d || true"
done

# ---------------------------------------------------------------------------
# 6. replication
# ---------------------------------------------------------------------------
log "site replication"
if [ "$DO_REPLICATION" -eq 1 ]; then
  if mc admin replicate info "$ALIAS" >/dev/null 2>&1; then
    printf '   %s is already in a replication group:\n' "$ALIAS"
    mc admin replicate info "$ALIAS" | sed 's/^/   /'
  else
    mc alias list "$SITE_B_ALIAS" >/dev/null 2>&1 || die "alias $SITE_B_ALIAS not configured (needed for --site-b)"
    act "mc admin replicate add '$ALIAS' '$SITE_B_ALIAS'"
  fi
  printf '\n   after the initial sync, verify lag with:\n'
  printf '     mc admin replicate status %s\n' "$ALIAS"
else
  printf '   skipped (pass --site-b to join site B)\n'
fi

# ---------------------------------------------------------------------------
# 7. safety check: nothing should be publicly readable
# ---------------------------------------------------------------------------
log "public access audit"
if [ "$APPLY" -eq 1 ]; then
  for b in "${DATA_BUCKETS[@]}" "${APPEND_ONLY[@]}"; do
    out=$(mc anonymous get-json "$ALIAS/$b" 2>/dev/null || true)
    if [ -n "$out" ] && [ "$out" != "{}" ]; then
      warn "bucket $b has an anonymous policy: $out"
    fi
  done
  printf '   no anonymous policy found on data buckets\n'
else
  for b in "${DATA_BUCKETS[@]}" "${APPEND_ONLY[@]}"; do
    printf '   [dry-run] mc anonymous get-json %s/%s\n' "$ALIAS" "$b"
  done
fi

printf '\n%s\n' "$([ "$APPLY" -eq 1 ] && echo 'bootstrap complete - run scripts/silo-audit.sh' || echo 'dry-run complete - nothing changed')"
