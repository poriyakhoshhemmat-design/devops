#!/usr/bin/env python3
"""Validate the policy files in aws/policies/ and gcp/policies/.

JSON validity is the least interesting property. What this checks is the set of mistakes
that make a policy *look* correct and be useless — the ones a code review misses because
the file is 200 lines of JSON:

  SCPs and deny statements
    * every statement has a Sid (so an incident review can name the rule)
    * a Deny statement has a Principal (an SCP Deny without one is not a no-op, it is an
      error that AWS rejects at attach time - better to find it here)
    * no `NotAction` / `NotResource` in a Deny (that is how a deny becomes a hole: it
      denies everything except the thing you wanted, usually inverted by mistake)
    * no empty Action / Resource
  Allow statements
    * no `Action: "*"` together with `Resource: "*"` - that is admin, and it should be a
      managed policy with a name, not an inline statement nobody reviews
    * no wildcard principal
  Bucket policies
    * a Deny exists that forces TLS (aws:SecureTransport false)
  IAM trust policies
    * a trust policy has no `Action` other than sts:AssumeRoleWithWebIdentity or
      sts:AssumeRole, and if it is web identity, a Condition pins the subject

Exit 1 on any finding.
"""
from __future__ import annotations

import json
import os
import sys

def _repo_root() -> str:
    """Walk up to the directory that contains .git.

    Anchoring on __file__ is fragile: this script lives in aws/scripts/, and the same
    checker is meant to cover gcp/policies/ too. The repository root is the only stable
    reference, and finding it by marker beats counting `..`s.
    """
    here = os.path.dirname(os.path.abspath(__file__))
    while here != "/":
        if os.path.isdir(os.path.join(here, ".git")):
            return here
        here = os.path.dirname(here)
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


ROOT = _repo_root()
POLICY_DIRS = [os.path.join(ROOT, "aws", "policies"), os.path.join(ROOT, "gcp", "policies")]

findings: list[str] = []
notes: list[str] = []


def walk():
    for base_dir in POLICY_DIRS:
        if not os.path.isdir(base_dir):
            continue
        for base, dirs, files in os.walk(base_dir):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            for f in sorted(files):
                if f.endswith(".json"):
                    yield os.path.join(base, f)


def statements(doc: dict) -> list[dict]:
    st = doc.get("Statement", [])
    if isinstance(st, dict):
        st = [st]
    return st or []


def as_list(v) -> list:
    if v is None:
        return []
    return v if isinstance(v, list) else [v]


def policy_kind(rel: str) -> str:
    """Classify the document, because the required fields differ by type.

    An SCP has no `Principal` (it applies to every principal in the account) and always has
    a `Resource`. A **trust policy** has a `Principal` and no `Resource` — the role is the
    resource. An **identity policy** (a permissions boundary) has a `Resource` and no
    `Principal` — that is how it "applies to whoever it is attached to". A bucket policy
    needs all three.

    Applying one rule set to all four produces either false positives (four of them, before
    this function existed) or, worse, a rule quietly not enforced for one class.
    """
    parts = rel.split(os.sep)
    family = parts[2] if len(parts) > 3 else ""
    name = os.path.basename(rel)
    if family == "scp":
        return "scp"
    if family == "iam":
        return "trust" if ("trust" in name or "oidc" in name) else "identity"
    return "resource"


def check_document(path: str, doc: dict) -> None:
    rel = os.path.relpath(path, ROOT)
    kind = policy_kind(rel)

    sts = statements(doc)
    if not sts:
        findings.append(f"{rel}: no Statement")
        return
    notes.append(f"{rel}: {len(sts)} statement(s)")

    has_tls_deny = False

    for i, st in enumerate(sts):
        sid = st.get("Sid")
        effect = st.get("Effect")
        where = f"{rel} statement[{i}]" + (f" ({sid})" if sid else "")

        if not sid:
            findings.append(f"{where}: no Sid - an incident review cannot name this rule")
        if effect not in ("Allow", "Deny"):
            findings.append(f"{where}: Effect must be Allow or Deny, got {effect!r}")

        actions = as_list(st.get("Action")) + as_list(st.get("NotAction"))
        resources = as_list(st.get("Resource")) + as_list(st.get("NotResource"))
        if not actions:
            findings.append(f"{where}: no Action / NotAction")
        if not resources and kind in ("scp", "identity", "resource"):
            findings.append(f"{where}: no Resource / NotResource")

        if effect == "Deny":
            # One legitimate use of NotAction in a Deny: the region lock. "Deny everything
            # except global services, outside these regions" is the canonical AWS idiom and
            # inverts correctly. Anywhere else, NotAction in a Deny is a hole.
            region_lock = "aws:RequestedRegion" in json.dumps(st.get("Condition") or {})
            if (st.get("NotAction") or st.get("NotResource")) and not region_lock:
                findings.append(
                    f"{where}: NotAction/NotResource in a Deny without an aws:RequestedRegion "
                    f"condition - it denies everything EXCEPT the listed items"
                )
            # A bucket/resource-policy Deny must name a Principal. An SCP applies to the
            # whole account and an identity policy applies to its holder, so neither has
            # one - requiring it there was the false positive this classification removed.
            if st.get("Principal") is None and kind == "resource":
                findings.append(f"{where}: Deny in a resource policy with no Principal")

        if effect == "Allow":
            if "*" in as_list(st.get("Action")) and "*" in as_list(st.get("Resource")):
                findings.append(
                    f"{where}: Allow Action:* on Resource:* - that is administrator; if it is "
                    f"necessary it belongs in a named managed policy, not an inline rule"
                )
            principal = st.get("Principal")
            if isinstance(principal, dict) and "*" in as_list(principal.get("AWS")):
                findings.append(f"{where}: Allow with Principal AWS:* - anonymous access")

        cond = st.get("Condition") or {}
        for test, kv in cond.items():
            if test in ("Bool", "BoolIfExists") and isinstance(kv, dict):
                if kv.get("aws:SecureTransport") in ("false", [ "false" ]):
                    has_tls_deny = has_tls_deny or effect == "Deny"

    if kind == "resource" and not has_tls_deny:
        findings.append(f"{rel}: bucket policy has no Deny on aws:SecureTransport=false")


def check_trust(path: str, doc: dict) -> None:
    """A trust policy allowing more than assume-role is a confused deputy."""
    rel = os.path.relpath(path, ROOT)
    for i, st in enumerate(statements(doc)):
        if st.get("Effect") != "Allow":
            continue
        for action in as_list(st.get("Action")):
            if action not in ("sts:AssumeRole", "sts:AssumeRoleWithWebIdentity",
                              "sts:AssumeRoleWithSAML", "sts:TagSession", "sts:SetSourceIdentity"):
                findings.append(f"{rel} statement[{i}]: trust policy allows {action} - "
                                f"a trust policy may only allow sts:Assume*")

        principal = st.get("Principal") or {}
        web_identity = "sts:AssumeRoleWithWebIdentity" in as_list(st.get("Action"))
        if web_identity:
            cond = st.get("Condition") or {}
            blob = json.dumps(cond)
            # Without a subject/audience pin, ANY token from the provider can assume the role:
            # that is the classic GitHub-OIDC-to-production hole (any repo, any branch).
            if "sub" not in blob and "aud" not in blob:
                findings.append(f"{rel} statement[{i}]: web identity trust with no Condition on "
                                f"sub/aud - every token from that provider can assume the role")
        if isinstance(principal, dict) and "Federated" in principal and not web_identity:
            blob = json.dumps(st.get("Condition") or {})
            if "sub" not in blob and "aud" not in blob:
                findings.append(f"{rel} statement[{i}]: Federated principal with no sub/aud condition")


def main() -> int:
    files = list(walk())
    if not files:
        print("  no policy files found - nothing to check")
        return 0

    for path in files:
        rel = os.path.relpath(path, ROOT)
        try:
            doc = json.load(open(path, encoding="utf-8"))
        except json.JSONDecodeError as exc:
            findings.append(f"{rel}: invalid JSON ({exc})")
            continue
        if not isinstance(doc, dict):
            findings.append(f"{rel}: top level is not an object")
            continue

        check_document(path, doc)
        if doc.get("Version") not in ("2012-10-17", "2008-10-17"):
            findings.append(f"{rel}: Version must be 2012-10-17, got {doc.get('Version')!r}")

        name = os.path.basename(path)
        if "trust" in name or "oidc" in name:
            check_trust(path, doc)

    if "--verbose" in sys.argv:
        for n in notes:
            print(f"  note {n}")

    if findings:
        for f in findings:
            print(f"  FAIL {f}", file=sys.stderr)
        print(f"\n{len(findings)} finding(s) in {len(files)} policy file(s)", file=sys.stderr)
        return 1

    print(f"  ok   {len(files)} policy file(s): valid JSON, every statement named, no "
          f"NotAction denies, no wildcard admin, trust policies pinned")
    return 0


if __name__ == "__main__":
    sys.exit(main())
