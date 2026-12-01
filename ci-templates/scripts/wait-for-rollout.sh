#!/usr/bin/env bash
# Wait for a rollout with a hard deadline, and print why it failed.
# Usage: scripts/wait-for-rollout.sh <namespace> <kind/name> [timeout]
set -Eeuo pipefail

ns="${1:?namespace required}"
target="${2:?kind/name required, e.g. deployment/api}"
timeout="${3:-300s}"

if ! kubectl -n "$ns" rollout status "$target" --timeout="$timeout"; then
  echo "rollout failed: $ns $target" >&2
  kubectl -n "$ns" get pods -o wide >&2 || true
  kubectl -n "$ns" describe "$target" | tail -40 >&2 || true
  kubectl -n "$ns" events --sort-by=.lastTimestamp | tail -20 >&2 || true
  exit 1
fi

echo "rollout complete: $ns $target"
