# devsecops — security as gates, not as a phase

Security work fails when it is a stage at the end of a project. It works when it is a
set of **gates on every change**, each one owning a different class of defect, and when
the one thing a gate cannot check (a running service) is attacked on a schedule.

```
commit ──▶ secret scan ──▶ SAST/SCA ──▶ build ──▶ image scan ──▶ SBOM + sign ──▶ deploy ──▶ DAST
              │              │                     │              │                        │
           gitleaks      sonar/snyk/trivy        trivy image      cosign           owasp-zap
           (block)       (block new)             (block crit)     (admission)      (nightly + gate)
```

## What is in this section

| Directory | Covers | Runs |
|---|---|---|
| [`sast/`](sast) | code, dependencies, secrets, IaC, images — `snyk/`, `trivy/`, `sonarqube/` | every MR |
| [`dast/`](dast) | the running application — `owasp-zap/` with scope files and alert thresholds | staging, nightly, release |
| [`pipeline/`](pipeline) | the reference CI graph that wires them in the right order with fail-fast | CI |
| [`supply-chain/`](supply-chain) | SBOM generation, cosign signing + attestation, verification at admission | build |
| [`policy/`](policy) | Kyverno policies: digest-pinned images, no `:latest`, signed images only, no privileged pods | admission |
| [`secrets/`](secrets) | gitleaks config, pre-commit hook, the rotation playbook when a key leaks | commit + incident |

## The gate ladder

Every control below answers a question no other control answers. The "fails as" column
is what the defect looks like when the gate is missing.

| Stage | Control | Fails as |
|---|---|---|
| commit | gitleaks (pre-commit + CI) | a live AWS key in git history, found by a stranger's bill |
| MR | SonarQube quality gate on new code | injection flaws shipping because "the project already had 800 issues" |
| MR | Snyk/Trivy SCA, `--fail-on=upgradable` | a CVE with an available fix sitting in the lockfile |
| MR | Trivy misconfig | a `resources: ["*"]` ClusterRole granting cluster-wide Secret read |
| build | Trivy image, `--exit-code 1` | the base image you inherited three months ago |
| build | SBOM written next to the tag | "are we affected?" answered by guessing |
| build | cosign sign + attest | an unsigned image that anyone with registry push can replace |
| admission | Kyverno: digest + signature + no privileged | the signature you generate but never verify |
| staging | ZAP API scan | a broken authorisation check on an endpoint no unit test covers |
| nightly | full ZAP + dependency re-scan | a CVE disclosed after your last build |

**Order matters more than tooling.** Secret scanning must run before anything is
pushed; image scanning before deploy; signing before the image is reachable; DAST after
the deploy. A pipeline that runs DAST on a host that already returns 500s produces a
report about the error page.

## The rule that keeps gates alive

> **Gate on new problems, track the old ones.**

A team that turns on SonarQube with whole-project thresholds gets 800 findings, argues
for a week, and disables the gate. The same tool gated on *new code* fails only on what
the author just wrote — see [`sast/docs/findings-policy.md`](sast/docs/findings-policy.md)
for the severity → SLA → suppression-with-expiry table used across this section.

## Supply chain: the part that is genuinely new work

| Step | Tool | Artefact |
|---|---|---|
| inventory | syft | CycloneDX SBOM, kept with the release |
| sign | cosign (keyless, OIDC) | a signature in the registry, next to the digest |
| attest | cosign attest (SLSA provenance) | "built by this pipeline, from this commit" |
| verify | Kyverno `verifyImages` | deploy is **rejected** unless the signature matches |

Without the last row the first three are documentation. `policy/kyverno-policies.yaml`
has the `ClusterPolicy` that makes it real, and `supply-chain/sign-and-attest.sh` is the
build-side half — both are needed for the loop to close.

## Secrets: detect, then rotate

Detection is cheap; rotation is the hard part. `secrets/README.md` is the playbook for
the worst 30 minutes of a project: which credential, what blast radius, what order to
rotate in, what to put in the postmortem. The short version: **rotate first, investigate
second, rewrite history never** — rewriting git does not un-leak a key that has been in
a clone for a week.

## Exceptions and risk acceptance

A suppressible gate is a gate people suppress. Every exception here carries **what, why,
who, until** (the same four fields in `sast/docs/findings-policy.md`):

| Tool | Mechanism | Expiry |
|---|---|---|
| Trivy | `.trivyignore.yaml` `expired_at` | native, auto-expires |
| Snyk | `.snyk` `expires:` | native |
| SonarQube | "Won't fix" + comment | monthly report by age |
| ZAP | `zap-rules.tsv` alert overrides | monthly review |
| Kyverno | `PolicyException` object | native TTL field |

An exception without a date is a permanent policy change disguised as a temporary one.

## Metrics that predict the next incident

| Metric | Why it is the right one |
|---|---|
| median time-to-fix by severity | the only number that tracks risk reduction |
| % of MRs passing security on first attempt | measures whether the gates are usable |
| images deployed without a signature | should be 0 — the only supply-chain KPI that matters |
| exceptions older than 90 days | debt with a security label |
| DAST coverage of published endpoints | "we scanned the login page" is the usual gap |
| ~~total open findings~~ | vanity: grows with code, shrinks with triage |

## Verification status

| Check | Status |
|---|---|
| `sast/` + `dast/` offline checks (shellcheck, structural, authorisation matrix) | passing — see each README |
| `pipeline/` + `policy/` + `supply-chain/` + `secrets/` configs | structurally validated by `scripts/check-devsecops.py` |
| A real end-to-end pipeline run | **not executed** here: no CI runner, no registry, no cluster. Every script prints its plan and refuses to pretend |
| Cosign signing + Kyverno admission | documented and validated for shape; the `verifyImages` policy is untested against a live webhook — stated rather than implied |
