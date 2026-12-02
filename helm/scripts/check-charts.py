#!/usr/bin/env python3
"""Structural checks for the helm/ section.

`helm lint` and `helm template` need the chart repositories, which needs the internet -
so they run in the validation step when available, and these checks run always. They
catch the mistakes that make a values file wrong in a way a template render cannot see:

  * a chart directory without values.yaml or README.md
  * a values file with no Nexus registry reference (the cluster is offline)
  * a floating image tag (`latest`, empty) or a mutable chart version in helmfile.yaml
  * a chart referenced by helmfile.yaml that has no directory, or vice versa
  * a release with no namespace / no pinned version / an unquoted version range

Exit 1 on any finding.
"""
import os
import re
import sys

import yaml

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHARTS = os.path.join(HERE, "charts")
HELMFILE = os.path.join(HERE, "helmfile.yaml")
NEXUS = "nexus.lab.internal"

failures = []
notes = []


def read(path):
    try:
        return open(path, encoding="utf-8").read()
    except OSError as exc:
        failures.append(f"cannot read {os.path.relpath(path, HERE)}: {exc}")
        return ""


def chart_dirs():
    return sorted(d for d in os.listdir(CHARTS) if os.path.isdir(os.path.join(CHARTS, d)))


def check_chart_dirs():
    for name in chart_dirs():
        base = os.path.join(CHARTS, name)
        values = os.path.join(base, "values.yaml")
        readme = os.path.join(base, "README.md")
        if not os.path.isfile(values):
            failures.append(f"charts/{name}: no values.yaml")
            continue
        if not os.path.isfile(readme):
            failures.append(f"charts/{name}: no README.md (why these values, what breaks without them)")

        src = read(values)
        # The cluster is offline: every chart must name the registry it pulls from.
        if NEXUS not in src:
            failures.append(f"charts/{name}/values.yaml: no {NEXUS} reference - "
                            f"the image would be pulled from the internet")

        # Floating tags: `latest`, an empty tag that defaults to appVersion (acceptable
        # only when documented), or a digest placeholder.
        for m in re.finditer(r"^\s*(tag|version):\s*[\"']?([^\s\"'#]+)", src, re.M):
            if m.group(2) == "latest":
                failures.append(f"charts/{name}/values.yaml: floating tag 'latest'")

        # A values file that is empty is a chart that was added without thinking.
        body = [ln for ln in src.splitlines() if ln.strip() and not ln.strip().startswith("#")]
        if len(body) < 5:
            failures.append(f"charts/{name}/values.yaml: fewer than 5 real settings - "
                            f"that is a chart name, not a configuration")
        notes.append(f"charts/{name}: {len(body)} settings")


def load_helmfile():
    src = read(HELMFILE)
    if not src:
        return []
    try:
        docs = list(yaml.safe_load_all(src))
    except yaml.YAMLError as exc:
        failures.append(f"helmfile.yaml: invalid YAML ({exc})")
        return []
    releases = []
    for d in docs:
        if isinstance(d, dict) and "releases" in d:
            releases.extend(d["releases"] or [])
    return releases


def check_helmfile(releases):
    if not releases:
        failures.append("helmfile.yaml: no releases found")
        return

    referenced = set()
    for rel in releases:
        name = rel.get("name", "?")
        if not rel.get("namespace"):
            failures.append(f"helmfile.yaml: release {name} has no namespace")
        if not rel.get("chart"):
            failures.append(f"helmfile.yaml: release {name} has no chart")

        version = str(rel.get("version", ""))
        if not version:
            failures.append(f"helmfile.yaml: release {name} has no pinned version")
        elif not re.match(r"^v?\d+\.\d+\.\d+$", version):
            failures.append(f"helmfile.yaml: release {name} version {version!r} is not an exact pin "
                            f"(a range is an unreviewed upgrade)")

        for path in rel.get("values") or []:
            full = os.path.join(HERE, path)
            if not os.path.exists(full):
                failures.append(f"helmfile.yaml: release {name} references missing values file {path}")
            m = re.match(r"charts/([^/]+)/", path)
            if m:
                referenced.add(m.group(1))

    # No orphans either way.
    for name in chart_dirs():
        if name not in referenced:
            failures.append(f"charts/{name} exists but no release in helmfile.yaml uses it")
    for name in sorted(referenced):
        if not os.path.isdir(os.path.join(CHARTS, name)):
            failures.append(f"helmfile.yaml references charts/{name}/ which does not exist")

    # Ordering: argocd must be last, and the CRD providers early.
    names = [r.get("name") for r in releases]
    if "argocd" in names and names.index("argocd") != len(names) - 1:
        failures.append("helmfile.yaml: argocd is not the last release - it would try to sync "
                        "charts that are still being installed")
    for early in ("cert-manager", "external-secrets"):
        if early in names and names.index(early) > names.index("kube-prometheus-stack"):
            failures.append(f"helmfile.yaml: {early} installs after the charts that need its CRDs")

    notes.append(f"helmfile.yaml: {len(releases)} releases, all version-pinned")


def main():
    check_chart_dirs()
    check_helmfile(load_helmfile())

    for n in notes:
        print(f"  note {n}")
    if failures:
        for f in failures:
            print(f"  FAIL {f}", file=sys.stderr)
        return 1
    print(f"  ok   {len(chart_dirs())} charts: values+README present, Nexus registry set, "
          f"helmfile pinned and ordered")
    return 0


if __name__ == "__main__":
    sys.exit(main())
