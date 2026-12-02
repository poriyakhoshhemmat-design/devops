#!/usr/bin/env python3
"""Fail when a doc points at a file that does not exist.

Why this exists: in this repo's own history, three directory renames (`k8s-platform/` ->
`kubernetes/`, `bootstrap/` -> `kubeadm/`, `production/` -> `manifests/`) each left stale
paths behind in a handful of READMEs. Every one was caught by a human reading, days later.
That is not a review process, it is luck.

The checker extracts backticked tokens and markdown links from every .md file and asserts
that anything that *looks like* a repo path resolves - relative to the file first, then to
the repo root, so both `docs/x.md` and `../kubernetes/x.yaml` work.

It deliberately ignores API paths (`pods/exec`), globs, URLs and anything with a variable,
because those are not files. Anything that would be a false positive belongs in ALLOW.

    python3 scripts/check-refs.py            # exit 1 on a broken reference
    python3 scripts/check-refs.py --verbose  # also list what was checked
"""
from __future__ import annotations

import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Top-level directories: a backticked token starting with one of these is a repo path.
SECTIONS = (
    "kubernetes", "helm", "databases", "observability", "devsecops", "nexus",
    "proxmox", "object-storage", "infrastructure-as-code", "ci-templates",
    "aws", "gcp", "docs", "scripts",
)

# Extensions that make a token a file even without a leading section name.
EXTS = (".md", ".yaml", ".yml", ".sh", ".json", ".conf", ".tf", ".py", ".sql", ".toml", ".cfg")

# Tokens that look like paths but are not repo files: Kubernetes API subresources, example
# names from command output, and prose that happens to contain a slash.
ALLOW = {
    "pods/exec", "pods/log", "pods/portforward", "pods/attach", "pods/proxy",
    "pods/eviction", "namespaces/kube-system", "api/v1", "v2/", "openapi/v3",
    "system:bootstrappers/kubeadm:default-node-token", "argoproj.io/Application",
    "kubernetes.io/hostname", "kubernetes.io/zone", "n/", "and/or", "i/o",
    "cpu/memory", "read/write", "s3/bucket", "hot/warm/cold",
    # paths that belong to *another* project: an example compose file in a CI component's
    # own docs, and a path inside the kubespray checkout (not this repo)
    "deploy/stack.yml",
    "roles/kubespray-defaults/defaults/main/k8s-cluster.yml",
}

LINK_RE = re.compile(r"\[[^\]]*\]\(([^)\s]+)\)")
CODE_RE = re.compile(r"`([^`\n]+)`")


def md_files() -> list[str]:
    out = []
    for base, dirs, files in os.walk(ROOT):
        # Skip every hidden directory, not just .git: .terraform/ vendors provider READMEs
        # that reference files inside the provider module, and a doc check has no business
        # reading them (it produced 19 false positives the first time).
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("node_modules", "__pycache__")]
        for f in files:
            if f.endswith(".md"):
                out.append(os.path.join(base, f))
    return sorted(out)


def candidates(path: str):
    """Yield (token, is_link) for things that might be repo paths."""
    with open(path, encoding="utf-8", errors="replace") as fh:
        text = fh.read()
    # fenced code blocks contain commands and output, not references - skip them
    text = re.sub(r"```.*?```", "", text, flags=re.S)

    for m in LINK_RE.finditer(text):
        yield m.group(1), True
    for m in CODE_RE.finditer(text):
        yield m.group(1).strip(), False


def looks_like_path(token: str, is_link: bool) -> bool:
    t = token.strip()
    if not t or t in ALLOW:
        return False
    if t.startswith(("http://", "https://", "mailto:", "#", "file:")):
        return False
    # Absolute OS paths (/etc/kubernetes/..., /var/lib/etcd) are configuration locations,
    # not repository files. Only a leading ./ or ../ or a section name is a repo path.
    if t.startswith("/"):
        return False
    # a variable, a glob, a placeholder, or a command
    if any(ch in t for ch in "*?<>${}()| \\\"'`"):
        return False
    if " " in t or ":" in t.split("/")[0]:
        return False
    # strip an anchor and a trailing slash
    t = t.split("#", 1)[0].rstrip("/")
    if not t:
        return False
    if is_link:
        return True
    if t.startswith("./") or t.startswith("../"):
        return True
    if "/" not in t:
        return False
    head = t.split("/", 1)[0]
    if head in SECTIONS:
        return True
    return t.endswith(EXTS)


def section_root(path: str) -> str | None:
    """The top-level section a file lives in: <repo>/<section>."""
    rel = os.path.relpath(path, ROOT)
    parts = rel.split(os.sep)
    if len(parts) > 1 and parts[0] in SECTIONS:
        return os.path.join(ROOT, parts[0])
    return None


def resolves(token: str, base: str, file_path: str) -> bool:
    """Three conventions are in use in this repo, so all three are accepted:
         1. relative to the file        (../docs/x.md, ./scripts/y.sh)
         2. relative to its section     (docs/x.md inside kubernetes/)
         3. relative to the repo root   (kubernetes/manifests/workloads)
    """
    t = token.split("#", 1)[0].strip()
    if not t:
        return True
    tries = [os.path.join(base, t), os.path.join(ROOT, t)]
    sec = section_root(file_path)
    if sec:
        tries.append(os.path.join(sec, t))
    return any(os.path.exists(c) for c in tries)


def main() -> int:
    verbose = "--verbose" in sys.argv
    broken: list[tuple[str, str]] = []
    checked = 0

    for path in md_files():
        rel = os.path.relpath(path, ROOT)
        base = os.path.dirname(path)
        seen = set()
        for token, is_link in candidates(path):
            t = token.split("#", 1)[0].strip()
            if not t or t in seen:
                continue
            if not looks_like_path(token, is_link):
                continue
            seen.add(t)
            checked += 1
            if not resolves(t, base, path):
                broken.append((rel, t))

    if verbose:
        print(f"  checked {checked} references in {len(md_files())} markdown files")

    if broken:
        by_file: dict[str, list[str]] = {}
        for rel, t in broken:
            by_file.setdefault(rel, []).append(t)
        for rel in sorted(by_file):
            print(f"  FAIL {rel}", file=sys.stderr)
            for t in sorted(set(by_file[rel])):
                print(f"         -> {t}", file=sys.stderr)
        print(f"\n{len(broken)} broken reference(s) in {len(by_file)} file(s)", file=sys.stderr)
        return 1

    print(f"  ok   {checked} references across {len(md_files())} markdown files resolve")
    return 0


if __name__ == "__main__":
    sys.exit(main())
