# sast — static analysis: code, dependencies, images, IaC

Static analysis looks at what you ship without running it. Four different questions
get lumped under "security scan", and each needs a different tool and a different
gate:

| Question | Class | Answered by | Where it runs |
|---|---|---|---|
| Is there a vulnerable *dependency* (CVE)? | **SCA** | Trivy, Snyk Open Source | every MR + image build |
| Does *our code* have an injection/deserialisation flaw? | **SAST** | SonarQube, Snyk Code | every MR |
| Did a secret get committed? | secret scanning | Trivy (`secret`), gitleaks | pre-commit + MR |
| Is the *infrastructure* misconfigured (Terraform, k8s, Docker)? | **IaC/misconfig** | Trivy (`misconfig`), Snyk IaC | MR that touches those paths |
| Is the *image* we built clean? | image scanning | Trivy (`image`), Snyk Container | after `docker build` |

This section has one directory per tool, each with its own config, script and
reasoning. They are complementary, not redundant — `docs/findings-policy.md`
explains how to merge their output so a team does not triage the same CVE twice.

```
                 ┌─────────────── sast/ ───────────────┐
  commit ───────▶│ trivy (secret, misconfig)            │──▶ block commit
  merge req ────▶│ sonarqube (code + quality gate)      │──▶ block merge
                 │ snyk (SCA + code + IaC)              │──▶ block merge
  image build ──▶│ trivy image (CVE in layers)          │──▶ block deploy
  nightly ──────▶│ snyk monitor + sonar branch analysis │──▶ ticket, not block
                 └──────────────────────────────────────┘
                          one policy, one severity table
```

## Contents

| Directory | Tool | Job here |
|---|---|---|
| [`snyk/`](snyk) | Snyk CLI + Snyk Code | dependency CVEs with fix PRs, code scanning, IaC; `monitor` for continuous alerts |
| [`trivy/`](trivy) | Aqua Trivy | filesystem + repo scan (deps, secrets, misconfig), image scan, SBOM generation; the "always available, no SaaS" fallback |
| [`sonarqube/`](sonarqube) | SonarQube (community) | real SAST (taint analysis), quality gate on *new code*, coverage and duplication |
| [`docs/findings-policy.md`](docs/findings-policy.md) | — | severity → gate mapping, triage SLAs, suppression with expiry, dedupe across tools |

## The gate philosophy (and why most teams get it wrong)

Most teams turn on a scanner, get 800 findings on legacy code, argue for a week,
then set everything to "warn". The result is a green pipeline and no security.

The rule used here: **gate on *new* problems, track the old ones.**

| Scope | Gate | Reason |
|---|---|---|
| new/changed code (MR diff) | **fail** on Critical/High | the author can fix it now, in context |
| new dependencies | **fail** if the introduced version has a Critical a fixed version resolves | one line in the lockfile |
| new image layer CVE | **fail** on Critical with a fix available | rebuild with the fixed base |
| pre-existing findings | warn, with a dated ticket | burning the team down gives you a bypassed gate |
| secrets | **always fail, no exceptions** | rotating is cheaper than leaking |

That is why SonarQube is configured with a quality gate on **new code** rather than
whole-project thresholds, and why Trivy runs with `--ignore-unfixed` in the MR gate
but without it in the nightly report.

## What is deliberately not here

| Not here | Why | Where |
|---|---|---|
| runtime/dynamic testing (ZAP) | it attacks a running app | [`../dast/`](../dast) |
| a vulnerability management platform | triage at scale is DefectDojo/Nexus IQ territory; this repo stops at "findings in CI + a policy" | out of scope |
| a real scanner binary in git | they are installed in CI images / on the scanner host | `scripts/` call them |
| org-wide dashboards | this monorepo runs Prometheus for infra, not for code | Grafana can scrape the JSON summaries the scripts emit |

## Quick start

```bash
# validate the configs and scripts without any scanner or server
cd sast && make validate

# per tool (see each README for prerequisites: SNYK_TOKEN, SONAR_TOKEN, docker)
cd sast/trivy      && ./scripts/trivy-scan.sh fs ..            # real, no account needed
cd sast/snyk       && ./scripts/snyk-scan.sh --mode test
cd sast/sonarqube  && docker compose -f config/docker-compose.yml up -d && ./scripts/sonar-scan.sh
```

`trivy` is the only one that runs with no account and no server, which is exactly
why the pre-commit and MR gates default to it and the SaaS tools add depth on top.

## Verification status

`shellcheck` + `bash -n` on every script, JSON/YAML parse on every config, and a real
`trivy fs` run against this repository (documented in `trivy/README.md`). Snyk and
SonarQube need credentials/a server: their scripts are written to fail with a clear
message rather than pretend to scan, and nothing here claims a finding that was not
produced by a real run.
