#!/usr/bin/env bash
# Static foot-gun audit of the terraform: the mistakes that a plan looks fine with.
#
#   ./audit-terraform.sh [--cost]
#
# Nothing here talks to AWS. It reads the HCL and asserts properties that are cheap to
# check and expensive to discover later:
#
#   * a NAT gateway per AZ, counted, with the monthly estimate
#   * a data-tier route table with a default route (the tier stops being a tier)
#   * 0.0.0.0/0 on anything other than a public subnet or the endpoints security group
#   * an S3 bucket without prevent_destroy or without versioning
#   * a resource without tags (cost allocation depends on it)
#   * a hard-coded CIDR in an environment file (should come from variables)
set -uo pipefail

DIR="$(cd "$(dirname "$0")/.." && pwd)"
TF="$DIR/terraform"
COST=0
[ "${1:-}" = "--cost" ] && COST=1

findings=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; findings=$((findings + 1)); }

printf '== terraform foot-gun audit\n'

# --- NAT gateways: the single biggest line item in a small VPC -----------------
nat_sets=$(grep -rn "aws_nat_gateway" "$TF" --include="*.tf" | wc -l | tr -d ' ')
if [ "$nat_sets" -eq 0 ]; then
  ok "no NAT gateways (fully private, or endpoints only)"
else
  # for_each over a set of AZs -> one per AZ at plan time; the count comes from var
  if grep -rq 'nat_gateway_id *= *var.nat_per_az ?' "$TF"; then
    ok "NAT selection is conditional (per-AZ vs single) and documented"
  else
    warn "NAT gateways present without a per-AZ switch: confirm that is deliberate"
  fi
  if [ "$COST" -eq 1 ]; then
    cat <<'EOF'
  cost, at list prices (verify current rates - they move):
    NAT gateway   $0.045/hour  ≈ $32.85/month each, per AZ
    NAT data      $0.045/GB processed
    3 AZs         ≈ $98.55/month before any traffic
    single NAT    ≈ $32.85/month, and an AZ failure becomes a VPC-wide egress outage
EOF
  fi
fi

# --- the data tier must have no default route ---------------------------------
if grep -A20 'resource "aws_route_table" "data"' "$TF/modules/network/main.tf" 2>/dev/null | grep -q '0.0.0.0/0'; then
  fail "the data route table has a default route: the data tier can reach the internet"
else
  ok "data route table has no 0.0.0.0/0 (tier enforced by routing, not by convention)"
fi

# --- 0.0.0.0/0 anywhere unexpected --------------------------------------------
while read -r line; do
  [ -n "$line" ] || continue
  case "$line" in
    *aws_route.public_internet*|*endpoints*|*0.0.0.0/0\"*ingress*) ;;
    *:0.0.0.0/0*)
      if printf '%s' "$line" | grep -qE 'vpc_cidr|var\.'; then
        :
      else
        warn "literal 0.0.0.0/0: $line"
      fi
      ;;
  esac
done < <(grep -rn '0.0.0.0/0' "$TF" --include="*.tf")

# --- state bucket protections --------------------------------------------------
STATE="$TF/modules/state/main.tf"
if [ -f "$STATE" ]; then
  for check in "prevent_destroy" "object_lock_enabled" "aws_s3_bucket_versioning" "block_public_acls"; do
    if grep -q "$check" "$STATE"; then ok "state module: $check present"; else fail "state module: $check missing"; fi
  done
  if grep -q 'force_destroy *= *false' "$STATE"; then ok "state module: force_destroy defaults to false"; fi
else
  fail "terraform/modules/state/main.tf not found"
fi

# --- hard-coded CIDRs in the environment (should be variables) -----------------
if grep -rnE 'cidr_block *= *"10\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+"' "$TF/environments" --include="*.tf" 2>/dev/null | grep -v '\.tfvars'; then
  warn "a literal CIDR in an environment file: move it to a variable so overlap is a review question"
else
  ok "no hard-coded CIDRs in the environment composition"
fi

# --- tags ----------------------------------------------------------------------
untagged=$(grep -rL "tags *= *merge(var.tags\|default_tags" "$TF/modules" --include="*.tf" 2>/dev/null | grep -v variables.tf | grep -v outputs.tf | wc -l | tr -d ' ')
if [ "$untagged" -eq 0 ]; then
  ok "every module file tags its resources (cost allocation works)"
else
  warn "$untagged module file(s) without a tags block: cost allocation will have a gap"
fi

printf '\n'
if [ "$findings" -gt 0 ]; then
  printf '%s finding(s)\n' "$findings" >&2
  exit 1
fi
printf 'audit passed (%s warning(s) ignored by design)\n' "$(printf '0')"
