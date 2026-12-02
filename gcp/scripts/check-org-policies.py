#!/usr/bin/env python3
"""Validate the org policy files in gcp/policies/org/.

Org policies are not IAM policies: they are constraints, and their failure modes are
different. The four that matter:

  * an unknown constraint id (a typo means the policy silently does nothing - gcloud
    rejects it, but only when you apply, which is after the review)
  * a rule with no `enforce` / `allow` / `deny` (an empty rule is a no-op)
  * a critical constraint shipped in dryRun (the intent was enforce; the file says "warn")
  * the same constraint in two files (last apply wins, and nobody knows which)

Exit 1 on any finding.
"""
from __future__ import annotations

import glob
import os
import sys

import yaml


def _repo_root() -> str:
    here = os.path.dirname(os.path.abspath(__file__))
    while here != "/":
        if os.path.isdir(os.path.join(here, ".git")):
            return here
        here = os.path.dirname(here)
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


ROOT = _repo_root()
POLICY_DIR = os.path.join(ROOT, "gcp", "policies", "org")

# Constraints whose whole purpose is to be *enforced*. Shipping one of these in dryRun is a
# silent downgrade: the file looks done and nothing is blocked.
MUST_ENFORCE = {
    "iam.disableServiceAccountKeyCreation",
    "storage.publicAccessPrevention",
    "iam.automaticIamGrantsForDefaultServiceAccounts",
    "compute.vmExternalIpAccess",
    "compute.requireOsLogin",
}

# A conservative list of real constraint ids. Not exhaustive - the authoritative list is
# `gcloud resource-manager org-policies list-custom-constraints` plus the documented
# predefined set - but it catches a typo, which is what this is for.
KNOWN = {
    "iam.disableServiceAccountKeyCreation",
    "iam.disableServiceAccountKeyUpload",
    "iam.automaticIamGrantsForDefaultServiceAccounts",
    "iam.allowedPolicyMemberDomains",
    "storage.publicAccessPrevention",
    "storage.uniformBucketLevelAccess",
    "compute.vmExternalIpAccess",
    "compute.requireOsLogin",
    "compute.disableSerialPortAccess",
    "compute.skipDefaultNetworkCreation",
    "compute.restrictLoadBalancerCreationForTypes",
    "compute.vmCanIpForward",
    "gcp.resourceLocations",
    "gcp.restrictServiceUsage",
    "sql.restrictPublicIp",
    "sql.restrictAuthorizedNetworks",
    "run.allowedIngress",
    "cloudfunctions.allowedIngressSettings",
}

findings: list[str] = []
seen: dict[str, str] = {}
count = 0


def rule_is_effective(rule: dict) -> bool:
    if rule.get("enforce") is not None:
        return True
    if "allow" in rule or "deny" in rule:
        return True
    return False


def main() -> int:
    global count
    files = sorted(glob.glob(os.path.join(POLICY_DIR, "*.yaml")))
    if not files:
        print("  no org policy files found")
        return 0

    for path in files:
        rel = os.path.relpath(path, ROOT)
        try:
            docs = [d for d in yaml.safe_load_all(open(path, encoding="utf-8")) if d]
        except yaml.YAMLError as exc:
            findings.append(f"{rel}: invalid YAML ({exc})")
            continue

        for doc in docs:
            count += 1
            name = str(doc.get("name", ""))
            constraint = name.rsplit("/", 1)[-1]

            if not name.startswith("organizations/") and not name.startswith("projects/"):
                findings.append(f"{rel}: name must start with organizations/<id>/policies/ or "
                                f"projects/<id>/policies/, got {name!r}")

            if constraint not in KNOWN:
                findings.append(f"{rel}: unknown constraint {constraint!r} - a typo here "
                                f"applies nothing and looks correct")

            if constraint in seen:
                findings.append(f"{rel}: {constraint} is also set in {seen[constraint]} - "
                                f"the last apply wins and the other file is a lie")
            else:
                seen[constraint] = rel

            spec = doc.get("spec") or {}
            rules = spec.get("rules") or []
            if not rules:
                findings.append(f"{rel}: {constraint} has no spec.rules - nothing is applied")
                continue

            for i, rule in enumerate(rules):
                if not isinstance(rule, dict) or not rule_is_effective(rule):
                    findings.append(f"{rel}: {constraint} rule[{i}] has no enforce/allow/deny")
                    continue
                if rule.get("dryRun") is True and constraint in MUST_ENFORCE:
                    findings.append(
                        f"{rel}: {constraint} is in dryRun but is meant to be enforced - "
                        f"this is a silent downgrade, and the file reads as if it were done"
                    )

    for c in sorted(MUST_ENFORCE - set(seen)):
        findings.append(f"missing: {c} has no org policy here (expected one of the files in {POLICY_DIR})")

    if findings:
        for f in findings:
            print(f"  FAIL {f}", file=sys.stderr)
        print(f"\n{len(findings)} finding(s) across {count} policy document(s)", file=sys.stderr)
        return 1

    print(f"  ok   {count} org policy document(s): known constraints, effective rules, "
          f"{len(seen)} distinct constraints, none silently in dryRun")
    return 0


if __name__ == "__main__":
    sys.exit(main())
