# dast — dynamic analysis: attack the running application

DAST is the only class of testing here that finds a bug **by exploiting it**. It has
no source access, so it cannot be argued with: if `/api/orders/1042` returns another
tenant's order because the ID is sequential, a scanner finds it whether or not the
code "looks" safe.

That is also why DAST is the one thing in this repository with an **authorisation
requirement**. Static analysis on your own code needs no permission. Sending attack
traffic at a host needs a written scope.

```
                 ┌──────────── dast/ ─────────────┐
   build done ──▶│ ZAP baseline  (passive,  5 min) │──▶ gate on High
   nightly ─────▶│ ZAP full      (active, 45 min)  │──▶ ticket, not gate
   nightly ─────▶│ ZAP API scan  (OpenAPI-driven)  │──▶ gate on High
   release ─────▶│ ZAP authenticated full scan     │──▶ manual review + report
                 └─────────────────────────────────┘
                    only against authorised targets
```

## Why only OWASP ZAP has a directory here

The brief named four tools — Snyk, Trivy, SonarQube, OWASP. Three of them are static
by construction, so they cannot live in a DAST directory without lying:

| Tool | Class | Where it lives | Why not here |
|---|---|---|---|
| Snyk | SCA + SAST + container | [`../sast/snyk`](../sast/snyk) | reads manifests and source; needs no running app |
| Trivy | SCA + misconfig + image | [`../sast/trivy`](../sast/trivy) | same: files, not HTTP |
| SonarQube | SAST | [`../sast/sonarqube`](../sast/sonarqube) | static analysis, by definition |
| **OWASP ZAP** | **DAST** | [`owasp-zap/`](owasp-zap) | attacks a running target — belongs here |

Two things worth adding when ZAP's coverage is not enough, deliberately left as
documented options rather than half-built directories:

| Tool | Adds | Cost |
|---|---|---|
| **nuclei** | templated checks for CVEs/misconfig on live hosts, very fast | template quality varies; false positives on non-matching stacks |
| **nikto** | old-school server misconfig sweep | noisy, dated signatures |

They complement ZAP (breadth of *known* issues) without replacing it (depth of
*unknown* issues via fuzzing).

## The DAST rule that matters more than the tool

> **A DAST scan is an attack. Only attack what you are authorised to attack.**

`docs/authorized-testing.md` is the scope-and-rules document; every script in
`owasp-zap/` requires a target and refuses to run against a host not listed in a
scope file. That is not bureaucracy — an active scan sends real exploit payloads
(SQLi, XSS, command injection) at every parameter, which against a third-party
service is a criminal offence in most jurisdictions and against your own production
service is an unplanned load test during business hours.

| Environment | Active scan? | When |
|---|---|---|
| local / CI ephemeral stack | yes | every build |
| staging (own infrastructure) | yes | nightly, rate-limited |
| production (own infrastructure) | **passive only** | continuously, if at all |
| anything you do not own | **never** | — |

## What DAST finds that SAST cannot, and vice versa

| Bug | SAST | DAST |
|---|---|---|
| SQL injection through a string concatenation | ✅ (taint) | ✅ (fuzzing) |
| IDOR — missing tenant check on an endpoint | ❌ | ✅ (two sessions, swap the ID) |
| authentication/session flaws (fixation, JWT confusion) | partly | ✅ |
| missing security headers, TLS config, CORS | ❌ | ✅ |
| business-logic abuse (apply the coupon 100 times) | ❌ | ❌ — needs a human |
| injection deep inside a library you never call | sometimes | ❌ |
| a vulnerable dependency with no reachable path | ✅ (noisy) | ❌ |

That last asymmetry is why this repo runs both and merges by severity rather than
trusting one scanner's count.

## Findings policy

Identical severity/SLA table as SAST — [`../sast/docs/findings-policy.md`](../sast/docs/findings-policy.md)
— with two DAST-specific amendments:

1. **A DAST High is production-reachable by definition.** The scanner exercised the
   path over the network, so there is no "unreachable code" argument. The only valid
   mitigation is a fix or a compensating control at the edge, documented.
2. **False positives need evidence, not opinion.** A ZAP finding is a request/response
   pair; the triage comment must include the request ID or a curl reproduction, or it
   is not a false positive.

## Quick start

```bash
cd dast && make validate            # scripts + plans, no target needed

# passive scan of a stack you own (docker required, 5 minutes)
cd dast/owasp-zap
./scripts/zap-scan.sh --mode baseline --target http://localhost:8080 --scope scope/local.yaml

# what a scan reports, without running one
./scripts/zap-scan.sh --help
```

## Verification status

`shellcheck` + `bash -n` on every script, YAML parse on every plan, and the ZAP
automation plan is validated as YAML against the job types ZAP 2.15 understands. No
target was scanned here: there is no authorised host reachable from this environment,
and inventing a scan result would defeat the entire point of a DAST directory.
`zap-scan.sh` exits 2 with an explicit message when no target or scope file is given.
