#!/usr/bin/env python3
"""Structural checks for the DAST configs.

The failure modes here are not parse errors, they are *permission* errors - a scan
that runs without a scope, or a scope that never expires, or a rules file that makes
every finding a warning. Each is green-looking and wrong.

Exit 1 on any finding.
"""
import datetime
import os
import sys

import yaml

# Paths are relative to dast/, wherever this is invoked from.
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

failures = []
notes = []


def read(path):
    full = path if os.path.isabs(path) else os.path.join(ROOT, path)
    try:
        return open(full, encoding="utf-8").read()
    except OSError as exc:
        failures.append(f"cannot read {path}: {exc}")
        return ""


def check_scopes():
    import glob

    for path in sorted(glob.glob(os.path.join(ROOT, "scope", "*.yaml"))):
        doc = yaml.safe_load(read(path)) or {}
        name = os.path.basename(path)
        until = doc.get("authorized_until")
        if not doc.get("authorized_by"):
            failures.append(f"{name}: no authorized_by - a scan needs a person's name on it")
        if until is None:
            failures.append(f"{name}: no authorized_until - authorisation must expire")
        else:
            if isinstance(until, str):
                try:
                    until = datetime.date.fromisoformat(until)
                except ValueError:
                    failures.append(f"{name}: authorized_until is not an ISO date: {until!r}")
                    until = None
            if until and until < datetime.date.today():
                failures.append(f"{name}: expired on {until} (scripts will refuse it anyway)")
        if not doc.get("targets"):
            failures.append(f"{name}: no targets listed")
        if doc.get("active_scanning") and not doc.get("exclude_paths"):
            notes.append(f"{name}: active scanning with no exclude_paths - check billing/webhook endpoints")
        if doc.get("active_scanning") and not doc.get("rate_limit_rps"):
            failures.append(f"{name}: active scanning without rate_limit_rps - that is a load test")
        notes.append(f"{name}: {len(doc.get('targets') or [])} target(s), active={bool(doc.get('active_scanning'))}")


def check_rules():
    path = "owasp-zap/config/zap-rules.tsv"
    rows = []
    for line in read(path).splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 2 or not parts[0].strip().isdigit():
            failures.append(f"{path}: malformed row: {line[:50]!r}")
            continue
        action = parts[1].strip()
        if action not in ("FAIL", "WARN", "IGNORE", "INFO"):
            failures.append(f"{path}: rule {parts[0]} has action {action!r}")
        rows.append((parts[0].strip(), action))
    fails = sum(1 for _, a in rows if a == "FAIL")
    ignores = [r for r, a in rows if a == "IGNORE"]
    if fails == 0:
        failures.append(f"{path}: no FAIL rules - the scan can never block the pipeline")
    # an IGNORE without a stated compensating control is the classic silent downgrade
    text = read(path)
    for rule in ignores:
        # the comment on the same line must explain the control
        for line in text.splitlines():
            if line.startswith(rule) and "\tIGNORE\t" in line:
                tail = line.split("\t")[-1].strip()
                if not tail:
                    failures.append(f"{path}: IGNORE for rule {rule} has no stated compensating control")
    notes.append(f"{path}: {len(rows)} rules ({fails} FAIL, {len(ignores)} IGNORE)")


def check_plan():
    path = "owasp-zap/config/zap-automation.yaml"
    doc = yaml.safe_load(read(path)) or {}
    ctx = (doc.get("env", {}).get("contexts") or [{}])[0]
    auth = ctx.get("authentication") or {}
    if not auth:
        failures.append(f"{path}: no authentication block - an unauthenticated scan of a login-gated app is theatre")
    else:
        verification = auth.get("verification") or {}
        if not verification.get("loggedInRegex"):
            failures.append(f"{path}: auth verification has no loggedInRegex - a failed login would look fine")
        if "password" in str(auth.get("parameters", {})).lower() and "${SCAN_PASSWORD}" not in str(auth.get("parameters", {})):
            failures.append(f"{path}: a literal password appears in the plan")

    jobs = [j.get("type") for j in doc.get("jobs") or []]
    for required in ("spider", "activeScan", "report"):
        if required not in jobs:
            failures.append(f"{path}: missing job '{required}'")
    if "passiveScan-wait" not in jobs:
        notes.append(f"{path}: no passiveScan-wait between spider and activeScan")

    # time bounds: an unbounded active scan is an unplanned load test
    for job in doc.get("jobs") or []:
        if job.get("type") == "activeScan":
            params = job.get("parameters") or {}
            for bound in ("maxRuleDurationInMins", "maxScanDurationInMins"):
                if bound not in params:
                    failures.append(f"{path}: activeScan has no {bound} - it can run forever")
            if params.get("threadPerHost", 1) > 4:
                notes.append(f"{path}: threadPerHost={params['threadPerHost']} is aggressive for staging")
    notes.append(f"{path}: jobs = {', '.join(str(j) for j in jobs)}")


def check_script():
    src = read("owasp-zap/scripts/zap-scan.sh")
    if "authorized_until" not in src:
        failures.append("zap-scan.sh: does not check authorized_until")
    if "active_scanning" not in src:
        failures.append("zap-scan.sh: does not check active_scanning before an active mode")
    if "exit 4" not in src:
        failures.append("zap-scan.sh: scope refusals must have their own exit code (4)")
    if "|| true" in src:
        failures.append("zap-scan.sh: contains '|| true' - a failed scan must not look like a pass")
    notes.append("zap-scan.sh: scope gate present (target list, expiry, active flag)")


def main():
    check_scopes()
    check_rules()
    check_plan()
    check_script()

    for n in notes:
        print(f"  note {n}")
    if failures:
        for f in failures:
            print(f"  FAIL {f}", file=sys.stderr)
        return 1
    print("  ok   scopes authorised+dated, rules can fail, plan authenticates and is time-bounded")
    return 0


if __name__ == "__main__":
    sys.exit(main())
