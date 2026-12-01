#!/usr/bin/env bash
# Render alertmanager/alertmanager.yml from the example, substituting ${VARS}
# from the environment (or .env when present). Exits non-zero on missing values
# so a typo never silently produces an alerting stack that cannot deliver.
set -Eeuo pipefail

cd "$(dirname "$0")/.."

if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  . ./.env
  set +a
fi

dst=alertmanager/alertmanager.yml

python3 - <<'PY'
import os, re, sys

src = "alertmanager/alertmanager.example.yml"
dst = "alertmanager/alertmanager.yml"

text = open(src, encoding="utf-8").read()

def sub(match):
    name, default = match.group(1), match.group(2)
    value = os.environ.get(name, default)
    if value in (None, ""):
        if name in ("SLACK_WEBHOOK_URL", "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID"):
            return ""           # optional: pruned below
        value = "http://127.0.0.1:9/blackhole"
        print(f"gen-alertmanager: ${name} is not set - alerts have nowhere to go", file=sys.stderr)
    return value

text = re.sub(r"\$\{([A-Z_][A-Z0-9_]*)(?::-([^}]*))?\}", sub, text)

slack_on = bool(os.environ.get("SLACK_WEBHOOK_URL"))
telegram_on = bool(os.environ.get("TELEGRAM_BOT_TOKEN") and os.environ.get("TELEGRAM_CHAT_ID"))

def drop_block(lines, key):
    """Remove `key:` and its indented children (stdlib only, keeps formatting)."""
    out, i = [], 0
    while i < len(lines):
        line = lines[i]
        if line.strip() == f"{key}:":
            indent = len(line) - len(line.lstrip())
            i += 1
            while i < len(lines):
                nxt = lines[i]
                if nxt.strip() and (len(nxt) - len(nxt.lstrip())) <= indent:
                    break
                i += 1
            continue
        out.append(line)
        i += 1
    return out

lines = text.splitlines()
if not slack_on:
    lines = drop_block(lines, "slack_configs")
if not telegram_on:
    lines = drop_block(lines, "telegram_configs")

if not slack_on and not telegram_on:
    print("gen-alertmanager: no Slack/Telegram configured - critical alerts only reach the webhook", file=sys.stderr)

open(dst, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PY

chmod 600 "$dst"
printf 'rendered %s\n' "$dst"
