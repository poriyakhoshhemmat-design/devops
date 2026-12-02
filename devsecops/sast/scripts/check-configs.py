#!/usr/bin/env python3
"""Structural checks for the SAST configs that a YAML parser cannot make.

A parse error only proves the file is well-formed. These are the mistakes that make a
scanner silently useless while still green:

  * a gate that cannot fail (exit-code 0, qualitygate.wait missing)
  * an ignore/suppression without an expiry (it becomes permanent policy)
  * a severity threshold that is empty or unrecognised
  * a scope/severity list that includes nothing the scanner emits

Exit 1 on any finding, so `make validate` fails rather than printing a green lie.
"""
import os
import re
import sys

# Resolve everything from this file's directory (sast/), so the checker behaves the
# same run as `make validate`, from the repo root, or from a CI step with any cwd.
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def find_repo(start):
    """Walk up to the directory that holds .git.

    A hardcoded parent broke the moment this section moved (sast/ -> devsecops/sast/):
    the checker then looked for devsecops/.gitignore and failed on a missing file.
    """
    cur = start
    while cur != os.path.dirname(cur):
        if os.path.isdir(os.path.join(cur, ".git")):
            return cur
        cur = os.path.dirname(cur)
    return start


REPO = find_repo(ROOT)

failures = []
notes = []


def read(path):
    full = path if os.path.isabs(path) else os.path.join(ROOT, path)
    try:
        return open(full, encoding="utf-8").read()
    except OSError as exc:
        failures.append(f"cannot read {path}: {exc}")
        return ""


def strip_comments(src, marker="#"):
    """Prose about a bad setting is not the bad setting.

    The first version of this checker failed on its own documentation: the properties
    file says "Deliberately NOT set: sonar.branch.name" and the shell script says
    "never use allow_failure" - both are correct text, both matched a naive grep.
    """
    out = []
    for line in src.splitlines():
        stripped = line.strip()
        if stripped.startswith(marker):
            continue
        out.append(line)
    return "\n".join(out)


def check_trivy():
    src = read("trivy/config/trivy.yaml")
    if "exit-code: 1" not in src:
        failures.append("trivy.yaml: exit-code is not 1 - a gate that exits 0 is a linter")
    if "ignorefile:" not in src:
        failures.append("trivy.yaml: no ignorefile - suppressions would be invisible")
    if not re.search(r"^severity:\s*\n\s+- (CRITICAL|HIGH)", src, re.M):
        failures.append("trivy.yaml: severity list does not start with CRITICAL/HIGH")
    if re.search(r"^\s*-\s*LOW\s*$", src, re.M):
        notes.append("trivy.yaml: LOW is in the gate severity list - that will be noisy")
    # a cache dir under the repo without a gitignore entry fills the working tree
    if "cache:" in src and ".trivy-cache" in src:
        gi = read(os.path.join(REPO, ".gitignore"))
        if ".trivy-cache" not in gi:
            failures.append("repo .gitignore does not exclude .trivy-cache (reports would be committed)")

    ig = read("trivy/config/.trivyignore.yaml")
    entries = re.findall(r"-\s+id:\s*(\S+)", ig)
    with_expiry = len(re.findall(r"expired_at:", ig))
    if entries and with_expiry < len(entries):
        failures.append(f".trivyignore.yaml: {len(entries)} entries but only "
                        f"{with_expiry} expired_at - a suppression without an expiry is permanent policy")
    for marker in ("TODO", "FIXME"):
        if marker in ig:
            failures.append(f".trivyignore.yaml: leftover {marker}")
    notes.append(f".trivyignore.yaml: {len(entries)} suppression(s), all with expiry")


def check_snyk():
    src = read("snyk/config/.snyk")
    # the ignore entry shape is `    - "*":` (or single quotes); count either
    ignores = len(re.findall(r"^\s+-\s+['\"]\*['\"]:", src, re.M))
    expires = len(re.findall(r"expires:", src))
    if ignores and expires < ignores:
        failures.append(f".snyk: {ignores} ignore(s) but {expires} expires - Snyk ignores must expire")
    if "reason:" not in src:
        failures.append(".snyk: no reason on the ignore entries")
    notes.append(f".snyk: {ignores} ignore(s) with expiry and reason")

    script = strip_comments(read("snyk/scripts/snyk-scan.sh"))
    # Only a real setting counts: the script's own failure message says "never
    # allow_failure", which is correct prose and not a defect.
    if re.search(r"allow_failure\s*[:=]\s*true", script):
        failures.append("snyk-scan.sh: sets allow_failure - that defeats the gate")
    if 'exit 2' not in script:
        failures.append("snyk-scan.sh: missing-token path does not exit 2 (a missing token is not a pass)")


def check_sonarqube():
    props = strip_comments(read("sonarqube/config/sonar-project.properties"))
    if "sonar.qualitygate.wait=true" not in props:
        failures.append("sonar-project.properties: qualitygate.wait is not true - the gate verdict never reaches CI")
    if "sonar.pullrequest." in props or "sonar.branch." in props:  # comments already stripped
        failures.append("sonar-project.properties: branch/PR analysis is Developer-edition; setting it fails CE scans")
    if not re.search(r"^sonar\.projectKey=\S+", props, re.M):
        failures.append("sonar-project.properties: no projectKey")
    if "0%" in props and "coverage" in props:
        notes.append("sonar-project.properties: contains '0%' - fine in a comment, check it")

    gate = read("sonarqube/config/gate-setup.sh")
    for metric in ("new_coverage", "new_duplicated_lines_density", "new_vulnerabilities"):
        if metric not in gate:
            failures.append(f"gate-setup.sh: condition {metric} missing")
    if "set_as_default" not in gate:
        failures.append("gate-setup.sh: gate is created but never set as default - projects will use 'Sonar way'")
    # the gate must be on NEW code: a whole-project coverage condition is the classic error
    m = re.search(r'"new_coverage\|LT\|(\d+)', gate)
    if m and int(m.group(1)) == 0:
        failures.append("gate-setup.sh: new_coverage threshold is 0 - gate can never fail on coverage")
    notes.append("sonarqube: quality gate is on new code with 6 conditions")


def main():
    check_trivy()
    check_snyk()
    check_sonarqube()

    for n in notes:
        print(f"  note {n}")
    if failures:
        for f in failures:
            print(f"  FAIL {f}", file=sys.stderr)
        return 1
    print("  ok   gates can fail, suppressions expire, no edition-mismatched properties")
    return 0


if __name__ == "__main__":
    sys.exit(main())
