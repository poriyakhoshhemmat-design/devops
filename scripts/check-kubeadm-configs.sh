#!/usr/bin/env bash
# Validate every kubeadm config with the real binary, if the binary is present.
#
#   ./scripts/check-kubeadm-configs.sh [--require]
#
# --require turns "kubeadm is not installed" into a failure. CI passes it (the pipeline
# downloads the pinned binary); a laptop does not, because requiring a 58 MB binary to run
# a documentation check is how people disable hooks.
#
# Why the real binary and not a YAML parser: the config API changed between v1beta3 and
# v1beta4. `kubeletExtraArgs` became a list of {name,value} instead of a map, and
# `discovery.timeout` moved to `timeouts.discovery`. A YAML linter reads those happily;
# kubeadm rejects them with an error that names the field.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Only the kubeadm configuration files. audit-policy.yaml lives in the same directory and is
# an audit.k8s.io/v1 Policy - kubeadm rejects it as "unknown configuration API", which is
# correct behaviour and a false failure for this check.
CONFIGS="$(cd "$ROOT" && printf '%s\n' \
  kubernetes/kubeadm/config/init-config.yaml \
  kubernetes/kubeadm/config/join-controlplane.yaml \
  kubernetes/kubeadm/config/join-worker.yaml)"
REQUIRE=0

for arg in "$@"; do
  case "$arg" in
    --require) REQUIRE=1 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$arg" >&2; exit 2 ;;
  esac
done

if ! command -v kubeadm >/dev/null 2>&1; then
  if [ "$REQUIRE" -eq 1 ]; then
    printf 'kubeadm not installed and --require was given\n' >&2
    printf 'install the pinned version (kubernetes/kubeadm/docs/01-preflight.md)\n' >&2
    exit 2
  fi
  printf 'kubeadm not installed: skipping %s\n' "$(printf '%s\n' "$CONFIGS" | wc -l | tr -d ' ') config(s)\n"
  printf 'this is the one gate that needs a binary; CI installs it\n'
  exit 0
fi

printf '== kubeadm %s\n' "$(kubeadm version -o short)"
failed=0
while read -r f; do
  [ -n "$f" ] || continue
  rel="${f#"$ROOT"/}"
  if out="$(kubeadm config validate --config "$f" 2>&1)"; then
    printf '  %-42s ok\n' "$rel"
  else
    printf '  %-42s FAIL\n' "$rel"
    printf '%s\n' "$out" | sed 's/^/        /'
    failed=$((failed + 1))
  fi
done <<< "$CONFIGS"

if [ "$failed" -gt 0 ]; then
  printf '\n%s config(s) rejected by kubeadm\n' "$failed" >&2
  exit 1
fi
printf 'all configs validate\n'
