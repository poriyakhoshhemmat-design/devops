# Findings policy: severity, gates, SLAs, suppressions

One policy for SAST and DAST. Without it every tool has its own idea of "high" and
the team spends its energy arguing rather than fixing.

## Severity → action

| Severity | MR gate (new findings) | Production/daily report | Fix SLA | Owner |
|---|---|---|---|---|
| **Critical** (CVSS ≥ 9.0, exploitable, reachable) | fail, no override | page | 24 h | service owner |
| **High** | fail | ticket | 7 days | service owner |
| **Medium** | warn | ticket | 30 days | team |
| **Low** | ignore in gate | backlog | next touch of the file | team |
| **Secret** | fail, always | page | rotate now | platform + author |

Two qualifiers that stop the table from being naive:

- **Reachability.** A `HIGH` CVE in a dev-only dependency that never ships is not a
  production High. Record the scope (dev/runtime) — Snyk marks it, Trivy reports the
  target, SonarQube reports the file. Gate on runtime scope; ticket for dev scope.
- **Fix availability.** A `CRITICAL` with no fixed version cannot be gated on
  forever: gate when a fix exists, and ticket the "no fix, not exploitable in our
  usage" case with a VEX-style note. Trivy's `--ignore-unfixed` exists exactly for
  this, and using it in the nightly report hides the problem — so the nightly run
  does *not* use it.

## Dedupe: one CVE, one ticket

The same vulnerable package shows up in Trivy (image), Snyk (lockfile) and often in
SonarQube's dependency check. Rules:

| Signal | Action |
|---|---|
| same CVE-XXXX in two tools | keep the one with a reachable path/fix; reference the other as "also reported by" |
| SCA vs image | the image result is authoritative for what runs; the lockfile result is the fix location |
| SBOM as the join key | CycloneDX `bom-ref` (purl) is what a vuln-management platform uses to merge duplicates |
| a finding in a vendored/generated file | fix at the source, suppress the generated copy with a comment |

## Suppressions must expire

Every suppression carries four fields: **what, why, who, until**. A suppression
without an expiry date is a policy change disguised as an exception.

| Tool | Mechanism | Expiry support |
|---|---|---|
| Trivy | `.trivyignore.yaml` entries with `expired_at` | yes, expires automatically |
| Snyk | `.snyk` policy with `expires: YYYY-MM-DD` | yes |
| SonarQube | issue → *Won't fix* / *False positive* with a comment | no native expiry — a monthly report lists them by age |
| ZAP (DAST) | `zap-rules.tsv` alert overrides | no native expiry — reviewed monthly |
| any | a `SECURITY-EXCEPTIONS.md` line for the ones with no native mechanism | review date |

Monthly job: list every suppression with its age, and anything older than 90 days
without a re-justification becomes a finding again.

## Gate implementation rules

1. **Gate on the diff, not the repo.** A tool that fails on the whole project on day
   one teaches people to bypass it.
2. **One blocking tool per stage.** MR: SonarQube quality gate + Trivy (secrets,
   misconfig, critical deps). Do not stack four blocking scanners on one MR — the
   developer waits 20 minutes and clicks "retry" until it passes.
3. **Fail closed on secrets, always.** A committed key is a live credential; the
   only acceptable pipeline outcome is "rotate, then re-run".
4. **Report JSON artefacts even on failure.** Every script in this section writes a
   machine-readable report to an artefact path before exiting non-zero, so triage
   does not require a re-run.
5. **The nightly/weekly scan is not a gate.** It is the thing that catches drift:
   new CVEs in unchanged dependencies, new rules in the scanner, upstream advisories.

## Metrics worth tracking (and the ones that are vanity)

| Metric | Why |
|---|---|
| median time to fix by severity | the only number that predicts risk reduction |
| % of MRs passing on first attempt | measures whether the gate is usable, not whether people are careless |
| new vs closed findings per week | trend, not absolute count |
| suppressions older than 90 days | debt with a security label |
| ~~total open findings~~ | vanity: it grows with code, shrinks with triage, means nothing alone |

## Escalation

| Situation | Action |
|---|---|
| Critical in production code, no fix | service owner + platform; mitigate at the edge (WAF, feature flag) and document |
| Secret leaked to a public place | rotate first, then incident, then postmortem — the git history rewrite is optional and slow |
| Same finding reopened twice | the fix was a suppression, not a fix: reopen with the owner's name |
| Tool produces >30% false positives | the tool is misconfigured for this codebase; tune rules or scope before gating |
