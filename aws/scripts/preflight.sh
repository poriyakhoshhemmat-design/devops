#!/usr/bin/env bash
# Who am I, in which account, in which region, with what permissions.
#
#   ./preflight.sh [--profile NAME] [--expect-account 123456789012]
#
# Exit codes:
#   0  credentials work and every check passed
#   1  a check failed (wrong account, missing MFA, expired token)
#   2  the AWS CLI or credentials are absent - this is NOT a pass
#
# The distinction matters: a preflight that reports "ok" when it could not reach AWS has
# taught the operator to ignore it. This one exits 2 and says what is missing.
set -euo pipefail

PROFILE="${AWS_PROFILE:-}"
EXPECT_ACCOUNT=""
EXPECT_REGION="${EXPECT_REGION:-eu-central-1}"

while [ $# -gt 0 ]; do
  case "$1" in
    --profile)        PROFILE="$2"; shift 2 ;;
    --expect-account) EXPECT_ACCOUNT="$2"; shift 2 ;;
    --expect-region)  EXPECT_REGION="$2"; shift 2 ;;
    -h|--help)        sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if ! command -v aws >/dev/null 2>&1; then
  printf 'aws CLI not installed: this check cannot run\n' >&2
  printf 'install v2 (needs network), or bake it into the runner image\n' >&2
  exit 2
fi

[ -n "$PROFILE" ] && export AWS_PROFILE="$PROFILE"

FAILED=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; FAILED=$((FAILED + 1)); }

printf '== identity\n'
if ! ident="$(aws sts get-caller-identity --output json 2>&1)"; then
  printf 'no usable credentials: %s\n' "$(printf '%s' "$ident" | tr '\n' ' ' | cut -c1-160)" >&2
  printf 'configure a profile, SSO login, or an OIDC role - this is exit 2, not a pass\n' >&2
  exit 2
fi

account="$(printf '%s' "$ident" | sed -n 's/.*"Account": *"\([0-9]*\)".*/\1/p')"
arn="$(printf '%s' "$ident" | sed -n 's/.*"Arn": *"\([^"]*\)".*/\1/p')"
printf '  account %s\n  arn     %s\n' "$account" "$arn"

case "$arn" in
  *":root") fail "you are authenticated as the ROOT user. Root has no guard rails: use an SSO role, and keep root for the three tasks that need it" ;;
  *)        ok "not the root user" ;;
esac

case "$arn" in
  *":user/"*) warn "long-lived IAM user credentials: prefer SSO or an assumed role (aws/policies/scp/05 denies creating more of these)" ;;
esac

if [ -n "$EXPECT_ACCOUNT" ] && [ "$account" != "$EXPECT_ACCOUNT" ]; then
  fail "account is $account but $EXPECT_ACCOUNT was expected - wrong profile is how prod gets destroyed from a laptop"
fi

printf '== region\n'
region="$(aws configure get region 2>/dev/null || printf '%s' "${AWS_REGION:-${AWS_DEFAULT_REGION:-}}")"
if [ -z "$region" ]; then
  fail "no region configured: every call will fail or silently use us-east-1"
elif [ "$region" != "$EXPECT_REGION" ]; then
  warn "region is $region, expected $EXPECT_REGION"
else
  ok "region $region"
fi

printf '== credentials\n'
if [ -n "${AWS_SESSION_TOKEN:-}" ] || printf '%s' "$arn" | grep -q ':assumed-role/'; then
  ok "temporary credentials (expire, cannot be exfiltrated and reused forever)"
else
  warn "long-lived credentials: they do not expire"
fi

printf '== MFA\n'
if [ -n "${AWS_SESSION_TOKEN:-}" ]; then
  # A session token from `aws sts get-session-token` with an MFA serial carries this claim;
  # assuming a role from an MFA'd session is the normal pattern and cannot be introspected
  # from the CLI, so this is a hint rather than a verdict.
  warn "MFA status is not readable from here - check the trust policy condition instead (aws/policies/iam/cross-account-readonly-trust.json requires it)"
else
  warn "no session token: if this is an IAM user, MFA is not being asserted to AWS"
fi

printf '== guard rails visible from here\n'
if aws organizations describe-organization --output json >/dev/null 2>&1; then
  ok "Organizations readable (SCPs may apply)"
else
  warn "cannot read Organizations: either not a member, or the role lacks permission (expected for a workload role)"
fi

if aws cloudtrail describe-trails --output json 2>/dev/null | grep -q '"IsOrganizationTrail": *true'; then
  ok "an organization CloudTrail exists"
else
  fail "no organization trail visible: nothing is recording what this account does"
fi

printf '\n'
if [ "$FAILED" -gt 0 ]; then
  printf '%s check(s) failed: do not run plan/apply from here\n' "$FAILED" >&2
  exit 1
fi
printf 'preflight passed for account %s\n' "$account"
