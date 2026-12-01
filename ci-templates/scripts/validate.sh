#!/usr/bin/env bash
# Local pre-push mirror of the pipeline: yaml syntax, shellcheck, template shape.
# CI runs the same thing, so a green local run means a green pipeline half the
# time - the other half is the parts that need a real runner.
set -Eeuo pipefail

cd "$(dirname "$0")/.."
fail=0

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }

log "yaml syntax (all templates, spec blocks included)"
while IFS= read -r f; do
  if ! python3 -c 'import sys,yaml; list(yaml.safe_load_all(open(sys.argv[1])))' "$f"; then
    echo "FAILED: $f"
    fail=1
  fi
done < <(find templates examples -name '*.yml' -o -name '*.yaml')
[ "$fail" -eq 0 ] && echo "yaml: ok"

log "component shape: every template declares spec.inputs and at least one job"
for f in templates/*/template.yml; do
  python3 - "$f" <<'PY' || fail=1
import sys, yaml
path = sys.argv[1]
docs = [d for d in yaml.safe_load_all(open(path)) if d]
spec = docs[0].get("spec", {})
jobs = [d for d in docs[1:] if isinstance(d, dict)]
if not spec.get("inputs"):
    sys.exit(f"{path}: missing spec.inputs")
if not jobs:
    sys.exit(f"{path}: no job definitions after the spec document")
for job in jobs:
    for name, body in job.items():
        if not isinstance(body, dict) or "script" not in body:
            sys.exit(f"{path}: job {name} has no script")
print(f"{path}: ok ({len(spec['inputs'])} inputs, {len(jobs)} job doc)")
PY
done

log "shellcheck"
if command -v shellcheck >/dev/null; then
  shellcheck --severity=warning scripts/*.sh && echo "shellcheck: ok"
else
  echo "shellcheck not installed - skipping"
fi

log "bash syntax of inline component scripts"
python3 - <<'PY'
import glob, re, subprocess, sys, yaml, tempfile, os
bad = 0
for path in glob.glob("templates/*/template.yml"):
    docs = [d for d in yaml.safe_load_all(open(path)) if d]
    for doc in docs[1:]:
        for name, body in doc.items():
            for line in body.get("script", []) or []:
                if line.startswith("set -euo pipefail") or "$(" in line:
                    with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False) as fh:
                        fh.write(line + "\n")
                        tmp = fh.name
                    rc = subprocess.run(["bash", "-n", tmp]).returncode
                    os.unlink(tmp)
                    if rc != 0:
                        print(f"bash -n failed: {path} job {name}")
                        bad = 1
sys.exit(bad)
PY

log "result"
if [ "$fail" -ne 0 ]; then
  echo "FAILED"
  exit 1
fi
echo "all checks passed"
