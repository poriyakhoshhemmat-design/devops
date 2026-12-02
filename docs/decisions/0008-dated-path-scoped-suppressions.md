# 0008 — scan suppressions are dated and path-scoped

**Status:** accepted · **Date:** 2026-12

## Context

Trivy and Snyk both produce findings that are, individually, accepted risks: a base image
distro package with no fix yet, a Kubernetes field that is required by a specific workload.
Every tool has a suppression mechanism `.trivyignore`, `.snyk`, inline annotations.

The default practice is a `.trivyignore` with bare IDs. It is also how a security gate stops
being a gate: the file grows, nothing expires, and a finding that was accepted for one
workload suppresses the same CVE in every workload forever.

## Decision

Every suppression carries three things in the file itself:

1. **an expiry date** — `expires: 2027-03-01`, or a dated comment that a checker enforces
2. **the path or workload it applies to** — not a global ID
3. **the reason**, in the words the reviewer will need in six months

Plus the rule that governs the file: **add an entry only for a finding a scan actually
produced.** A speculative suppression hides a future real finding, which is worse than the
finding.

## Alternatives rejected

| Option | Why not |
|---|---|
| **bare IDs** (`.trivyignore` with one CVE per line) | no owner, no expiry, no scope. Grows monotonically and is never re-read |
| **`--severity HIGH` to lower the bar** | hides entire classes of finding to remove a few. The gate then reports nothing at all, which is indistinguishable from success |
| **exempt the whole directory** (`--skip-dirs`) | one suppressed path is one exception; a skipped directory is an unmonitored surface |
| **no suppressions, fix everything** | correct, and not achievable: an upstream distro package with no fixed version cannot be fixed by the consumer. The honest artifact is a dated, owned exception |
| **a separate risk register outside the repo** | it drifts from the code within a month. The exception belongs next to what it excepts |

## Consequences

Good: `trivy fs .` on this repo went 8 findings → 5, CRITICAL 0, and every remaining one is
either fixed-in-code or an entry with a date in `.trivyignore.yaml`.

Good: the dated entries are readable as a risk log — "what did we accept, when, and does it
still apply" is a query against the file, not an archaeology project.

Bad: **the expiry is enforced by discipline, not by the scanner.** Trivy ignores an expired
entry's date; it still suppresses. A scheduled job that fails the build when an entry is past
its date is the missing piece — noted rather than pretended.

Bad: Snyk's policy file is less expressive than a comment, so its reasons live beside the
file (`devsecops/sast/docs/findings-policy.md`) rather than in it. Inconsistent with Trivy,
and stated.

## Related

`devsecops/sast/trivy/config/.trivyignore.yaml`, `devsecops/sast/snyk/config/.snyk`,
`devsecops/sast/docs/findings-policy.md`, `docs/field-notes.md` #1 (the CRITICAL that a
`resources: ["*"]` viewer role produced).
