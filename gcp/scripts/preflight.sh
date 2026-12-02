#!/usr/bin/env bash
# Who am I, in which project, and with what identity.
#
#   ./preflight.sh [--expect-project <id>] [--expect-account <email>]
#
# Exit codes: 0 ok, 1 a check failed, 2 gcloud or credentials are missing.
#
# The check that matters most here is the *type* of credential: user, service account key, or
# federated. A service account key found in a CI environment is the finding, not a detail.
set -euo pipefail

EXPECT_PROJECT="${EXPECT_PROJECT:-}"
EXPECT_ACCOUNT="${EXPECT_ACCOUNT:-}"

while [ $# -gt 0 ]; do
  case "$1" in
    --expect-project) EXPECT_PROJECT="$2"; shift 2 ;;
    --expect-account) EXPECT_ACCOUNT="$2"; shift 2 ;;
    -h|--help)        sed -n '2,12p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; exit 2 ;;
  esac
done

if ! command -v gcloud >/dev/null 2>&1; then
  printf 'gcloud not installed: this check cannot run\n' >&2
  printf 'install the SDK, or use a runner image that has it\n' >&2
  exit 2
fi

FAILED=0
ok()   { printf '  [ ok ] %s\n' "$1"; }
warn() { printf '  [warn] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1"; FAILED=$((FAILED + 1)); }

printf '== identity\n'
if ! acct="$(gcloud config get-value account 2>/dev/null)"; then
  printf 'no gcloud configuration\n' >&2; exit 2
fi
if [ -z "$acct" ] || [ "$acct" = "(unset)" ]; then
  printf 'no active account: run `gcloud auth login` or `gcloud auth activate-service-account`\n' >&2
  exit 2
fi
printf '  account %s\n' "$acct"

case "$acct" in
  *.gserviceaccount.com)
    if [ -n "${GOOGLE_APPLICATION_CREDENTIALS:-}" ]; then
      fail "authenticated with a SERVICE ACCOUNT KEY FILE: this is the credential that should not exist (policies/org/01). Use Workload Identity Federation."
    else
      warn "service account identity: acceptable on a VM with an attached SA, suspicious if this is a laptop"
    fi
    ;;
  *) ok "user identity" ;;
esac

if [ -n "$EXPECT_ACCOUNT" ] && [ "$acct" != "$EXPECT_ACCOUNT" ]; then
  fail "account is $acct, expected $EXPECT_ACCOUNT - wrong identity is how prod gets changed by accident"
fi

printf '== project\n'
proj="$(gcloud config get-value project 2>/dev/null || true)"
if [ -z "$proj" ] || [ "$proj" = "(unset)" ]; then
  fail "no project set: every command will fail or hit the wrong one"
elif [ -n "$EXPECT_PROJECT" ] && [ "$proj" != "$EXPECT_PROJECT" ]; then
  fail "project is $proj, expected $EXPECT_PROJECT"
else
  ok "project $proj"
fi

printf '== org policies (the guard rails)\n'
# Readable only with org-level access; absence is not a failure for a project-level identity.
if policies="$(gcloud resource-manager org-policies list --project="$proj" --format='value(constraint)' 2>/dev/null)"; then
  for c in iam.disableServiceAccountKeyCreation storage.publicAccessPrevention compute.requireOsLogin; do
    if printf '%s\n' "$policies" | grep -qx "$c"; then ok "$c present"; else fail "$c NOT enforced on this project"; fi
  done
else
  warn "cannot list org policies (no org-level read access): the guard rails are unverified from here"
fi

printf '== budget\n'
billing="$(gcloud billing projects describe "$proj" --format='value(billingEnabled)' 2>/dev/null || printf 'unknown')"
case "$billing" in
  True) ok "billing enabled" ;;
  False) fail "billing disabled: the project cannot create resources" ;;
  *) warn "billing state unreadable" ;;
esac

printf '\n'
if [ "$FAILED" -gt 0 ]; then
  printf '%s check(s) failed: do not plan/apply from here\n' "$FAILED" >&2
  exit 1
fi
printf 'preflight passed for %s / %s\n' "$acct" "${proj:-no-project}"
