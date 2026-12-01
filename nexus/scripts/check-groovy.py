#!/usr/bin/env python3
"""Structural sanity check for the Nexus provisioning script (config/repos.groovy).

There is no Groovy runtime and no Nexus instance in this repo's validation path, so
this does NOT execute or fully parse the script. It catches what a careless edit
actually produces:

  1. unbalanced braces/parens/brackets  -> the upload fails with a cryptic error
  2. a create call outside an existence guard -> the bootstrap is not idempotent
     and fails halfway through a re-run
  3. leftover placeholder text in a code position

Delimiter counting uses a small state machine (strings and //, /* */ comments are
skipped), because a regex mangles any file containing an apostrophe inside a string
- which this one does.

Exit 1 on any finding so `make validate` fails instead of printing a green lie.
"""
import re
import sys

PAIRS = {"}": "{", ")": "(", "]": "["}


def check_delimiters(src):
    problems = []
    stack = []
    state = None  # None | 'sq' | 'dq' | 'line' | 'block'
    line = 1
    i = 0
    while i < len(src):
        ch = src[i]
        nxt = src[i + 1] if i + 1 < len(src) else ""
        if ch == "\n":
            line += 1
            if state == "line":
                state = None
            i += 1
            continue
        if state == "line":
            i += 1
            continue
        if state in ("sq", "dq"):
            if ch == "\\":
                i += 2
                continue
            if (state == "sq" and ch == "'") or (state == "dq" and ch == '"'):
                state = None
            i += 1
            continue
        if state == "block":
            if ch == "*" and nxt == "/":
                state = None
                i += 2
                continue
            i += 1
            continue
        if ch == "/" and nxt == "/":
            state = "line"
            i += 2
            continue
        if ch == "/" and nxt == "*":
            state = "block"
            i += 2
            continue
        if ch == "'":
            state = "sq"
            i += 1
            continue
        if ch == '"':
            state = "dq"
            i += 1
            continue
        if ch in "{([":
            stack.append((ch, line))
        elif ch in "})]":
            if not stack:
                problems.append(f"stray '{ch}' at line {line}")
            else:
                opened, opened_at = stack.pop()
                if PAIRS[ch] != opened:
                    problems.append(f"line {line}: '{ch}' closes '{opened}' opened at line {opened_at}")
        i += 1
    for opened, opened_at in stack:
        problems.append(f"unclosed '{opened}' opened at line {opened_at}")
    return problems


def check_guards(src):
    """Every repository.create*/security.addRole must sit under an existence check."""
    problems = []
    creates = [m.start() for m in re.finditer(r"repository\.create[A-Za-z]+", src)]
    roles = [m.start() for m in re.finditer(r"security\.addRole\(", src)]

    guarded = 0
    for pos in creates:
        # 1200 chars covers an if-block wrapped around a try/catch retry
        window = src[max(0, pos - 1200):pos]
        if "repoExists(" in window:
            guarded += 1
        else:
            problems.append(f"repository.create at line {src[:pos].count(chr(10)) + 1} has no repoExists() guard")

    guarded_roles = 0
    for pos in roles:
        window = src[max(0, pos - 1200):pos]
        if "roleExists(" in window:
            guarded_roles += 1
        else:
            problems.append(f"security.addRole at line {src[:pos].count(chr(10)) + 1} has no roleExists() guard")

    return problems, guarded, guarded_roles


def main(path):
    src = open(path, encoding="utf-8").read()

    problems = check_delimiters(src)
    guard_problems, guarded, guarded_roles = check_guards(src)
    problems += guard_problems

    for marker in ("TODO", "REPLACE_ME", "CHANGEME", "<password>"):
        if marker in src:
            problems.append(f"leftover placeholder text: {marker}")

    creates = len(re.findall(r"repository\.create[A-Za-z]+", src))
    roles = len(re.findall(r"security\.addRole\(", src))
    print("groovy structure (%s): %d create call(s), %d guarded; %d addRole call(s), %d guarded"
          % (path, creates, guarded, roles, guarded_roles))

    if problems:
        for p in problems:
            print("  FAIL " + p, file=sys.stderr)
        return 1

    print("  ok   balanced delimiters, every create/addRole under an existence guard, no placeholders")
    print("  note this proves structure only - the Groovy has not been executed against Nexus")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: check-groovy.py <file.groovy>")
    sys.exit(main(sys.argv[1]))
