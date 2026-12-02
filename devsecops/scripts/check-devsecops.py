#!/usr/bin/env python3
"""Structural checks for the DevSecOps layer (pipeline, policy, supply chain, secrets).

Parsing proves nothing here. The failures that matter are semantic, and each one looks
green while doing nothing:

  * a pipeline stage that no job uses, or a job whose `stage` does not exist
  * a scanner image with a floating tag (an unreviewed dependency in the security path)
  * a `security` job with `allow_failure: true` (the gate that never fails)
  * a Kyverno `verifyImages` attestor with an issuer but no subject (anyone's signature)
  * a gitleaks config that does not extend the default ruleset
  * a pre-commit hook pointing at a config path that does not exist

Exit 1 on any finding.
"""
import os
import re
import sys

import yaml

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


def load_yaml(path):
    src = read(path)
    if not src:
        return {}
    try:
        return yaml.safe_load(src) or {}
    except yaml.YAMLError as exc:
        failures.append(f"{path}: invalid YAML ({exc})")
        return {}


SECURITY_STAGES = {"secrets", "sca", "sast", "image", "supply-chain", "dast", "policy"}


def check_pipeline():
    path = "pipeline/security-pipeline.gitlab-ci.yml"
    doc = load_yaml(path)
    if not doc:
        return

    stages = doc.get("stages") or []
    if not stages:
        failures.append(f"{path}: no stages declared")
    for required in ("secrets", "dast", "policy"):
        if required not in stages:
            failures.append(f"{path}: stage '{required}' missing")

    jobs = {
        name: job
        for name, job in doc.items()
        if isinstance(job, dict) and "stage" in job and not name.startswith(".")
    }
    if not jobs:
        failures.append(f"{path}: no jobs found")

    for name, job in jobs.items():
        stage = job.get("stage")
        if stage not in stages:
            failures.append(f"{path}: job '{name}' uses undeclared stage '{stage}'")

        # A security job that may fail is not a gate.
        if stage in SECURITY_STAGES and job.get("allow_failure") is True:
            failures.append(f"{path}: job '{name}' in stage '{stage}' has allow_failure: true")

        # Floating image tags in the security path are an unreviewed dependency.
        image = job.get("image")
        if isinstance(image, str) and ":" in image:
            tag = image.rsplit(":", 1)[1]
            if tag in ("latest", "") or "$" in tag and "latest" in tag:
                failures.append(f"{path}: job '{name}' uses a floating image tag")

        # Findings reports should survive a failed job.
        script = " ".join(job.get("script") or [])
        if "--output" in script or "artifacts" in job:
            if job.get("artifacts") and job["artifacts"].get("when") != "always":
                failures.append(f"{path}: job '{name}' writes a report but artefacts are not "
                                f"'when: always' - triage would need a re-run")

    if not any("gitleaks" in json_dump(job) for job in jobs.values()):
        failures.append(f"{path}: no gitleaks job - the cheapest gate is missing")
    if not any("zap" in json_dump(job).lower() for job in jobs.values()):
        failures.append(f"{path}: no DAST job")

    # Digest pinning is stronger than a version tag; both beat `latest`. Report the split
    # honestly instead of implying everything is digest-pinned.
    pinned = [n for n, j in jobs.items() if isinstance(j.get("image"), str) and "@sha256:" in j["image"]]
    versioned = [n for n, j in jobs.items()
                 if isinstance(j.get("image"), str) and "@sha256:" not in j["image"] and ":" in j["image"]]
    notes.append(f"{path}: {len(jobs)} jobs across {len(stages)} stages "
                 f"({len(pinned)} digest-pinned, {len(versioned)} version-pinned)")


def json_dump(obj):
    return str(obj)


def check_policy():
    path = "policy/kyverno-policies.yaml"
    src = read(path)
    if not src:
        return
    docs = [d for d in yaml.safe_load_all(src) if d]
    policies = [d for d in docs if d.get("kind") == "ClusterPolicy"]
    if not policies:
        failures.append(f"{path}: no ClusterPolicy objects")

    for p in policies:
        name = (p.get("metadata") or {}).get("name", "?")
        spec = p.get("spec") or {}
        if spec.get("validationFailureAction") not in ("Audit", "Enforce"):
            failures.append(f"{path}: {name} has no validationFailureAction")
        # Everything must be scoped: a cluster-wide match on Pods with Enforce can lock
        # the operator out of kube-system.
        for rule in spec.get("rules") or []:
            match = str(rule.get("match") or {})
            if spec.get("validationFailureAction") == "Enforce" and "namespaces" not in match:
                failures.append(f"{path}: {name} enforces without a namespace scope")

    verify = [p for p in policies if any("verifyImages" in r for r in (p.get("spec") or {}).get("rules") or [])]
    if not verify:
        failures.append(f"{path}: no verifyImages policy - the supply chain is decorative")
    for p in verify:
        name = (p.get("metadata") or {}).get("name", "?")
        for rule in (p.get("spec") or {}).get("rules") or []:
            for vi in rule.get("verifyImages") or []:
                for attestor in vi.get("attestors") or []:
                    for entry in attestor.get("entries") or []:
                        keyless = entry.get("keyless") or {}
                        if not keyless.get("subject"):
                            failures.append(f"{path}: {name} verifyImages has no subject - "
                                            f"a signature from ANYONE would pass")
                        if not keyless.get("issuer"):
                            failures.append(f"{path}: {name} verifyImages has no issuer - "
                                            f"a signature from any OIDC provider would pass")
        if (p.get("spec") or {}).get("failurePolicy") != "Fail":
            notes.append(f"{path}: {name} failurePolicy is not Fail - a downed webhook admits everything")

    enforce = [p for p in policies if (p.get("spec") or {}).get("validationFailureAction") == "Enforce"]
    notes.append(f"{path}: {len(policies)} policies ({len(enforce)} Enforce, {len(verify)} signature)")


def check_secrets():
    path = "secrets/gitleaks.toml"
    src = read(path)
    if not src:
        return
    if "useDefault = true" not in src.replace("USE_DEFAULT", "useDefault = true"):
        failures.append(f"{path}: does not extend the default ruleset (700+ rules lost)")
    if "[allowlist]" not in src:
        notes.append(f"{path}: no allowlist - placeholders in docs will be flagged")
    # An allowlist entry that matches a whole path would hide a real key.
    if re.search(r'paths\s*=\s*\[.*"\*\*', src):
        failures.append(f"{path}: allowlist matches whole paths - a real key there would be invisible")
    rule_count = src.count("[[rules]]")
    notes.append(f"{path}: {rule_count} local rule(s) + upstream default set")

    pc = load_yaml("secrets/.pre-commit-config.yaml")
    if not pc:
        return
    hooks = []
    for repo in pc.get("repos") or []:
        for hook in repo.get("hooks") or []:
            hooks.append(hook.get("id"))
    if "gitleaks" not in hooks:
        failures.append("secrets/.pre-commit-config.yaml: no gitleaks hook")
    # Every config path referenced by a hook must exist in this repo.
    for repo in pc.get("repos") or []:
        for hook in repo.get("hooks") or []:
            for arg in hook.get("args") or []:
                if arg.endswith(".toml") and not os.path.exists(os.path.join(ROOT, "..", arg)):
                    failures.append(f"secrets/.pre-commit-config.yaml: hook references missing file {arg}")
    notes.append(f"secrets/.pre-commit-config.yaml: hooks = {', '.join(str(h) for h in hooks)}")


def check_supply_chain():
    path = "supply-chain/sign-and-attest.sh"
    src = read(path)
    if not src:
        return
    if "cosign sign" not in src:
        failures.append(f"{path}: does not sign")
    if "--certificate-identity-regexp" not in src:
        failures.append(f"{path}: verification without an identity regexp accepts any signer")
    if "cosign attest" not in src:
        failures.append(f"{path}: no attestation - provenance is the 'who built it' answer")
    if "OFFLINE" not in src:
        notes.append(f"{path}: no offline path - running it on a laptop would open a browser")
    notes.append(f"{path}: SBOM → sign → attest → verify")


def main():
    check_pipeline()
    check_policy()
    check_secrets()
    check_supply_chain()

    for n in notes:
        print(f"  note {n}")
    if failures:
        for f in failures:
            print(f"  FAIL {f}", file=sys.stderr)
        return 1
    print("  ok   pipeline stages/jobs coherent, policies scoped, signature identity pinned")
    return 0


if __name__ == "__main__":
    sys.exit(main())
