#!/usr/bin/env bash
# Personalize the profile README for a given GitHub account.
# Usage: ./scripts/personalize.sh <github-username> <display-name> <email> [linkedin]
set -euo pipefail

if [ $# -lt 3 ]; then
  echo "usage: $0 <github-username> <display-name> <email> [linkedin]" >&2
  exit 1
fi

USERNAME="$1"
NAME="$2"
EMAIL="$3"
LINKEDIN="${4:-}"

README="$(cd "$(dirname "$0")/.." && pwd)/README.md"

sed -i \
  -e "s|username=poriya|username=${USERNAME}|g" \
  -e "s|^# Poriya$|# ${NAME}|" \
  -e "s|\[@poriya\](https://github.com/poriya)|[@${USERNAME}](https://github.com/${USERNAME})|" \
  -e "s|poriya@example.com|${EMAIL}|" \
  "$README"

if [ -n "$LINKEDIN" ]; then
  printf -- '- LinkedIn: %s\n' "$LINKEDIN" >> "$README"
fi

echo "Personalized README for ${NAME} (@${USERNAME})"
grep -n "github.com/\|@\${USERNAME}\|username=" "$README" | head -10
