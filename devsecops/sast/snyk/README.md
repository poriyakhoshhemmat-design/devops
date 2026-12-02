# snyk — dependency CVEs with a fix attached

Snyk's differentiator is not detection (Trivy finds the same CVEs) — it is **the
fix**: a computed upgrade path and an automated PR per finding, plus continuous
monitoring for CVEs disclosed *after* your last commit.

Three products are used here, and they answer different questions:

| Product | Question | Command |
|---|---|---|
| Snyk Open Source (SCA) | which dependency has a CVE, and what version fixes it? | `snyk test`, `snyk monitor` |
| Snyk Code (SAST) | does *our* code have an injection/deserialisation flaw? | `snyk code test` |
| Snyk Container | does the image base have CVEs? | `snyk container test` |
| Snyk IaC | is the Terraform/k8s misconfigured? | `snyk iac test` |

`test` is a gate (exit code), `monitor` is a registration: it uploads the dependency
tree to Snyk so that a CVE published next month triggers an alert without any commit
happening. **Both matter** — a team that only runs `test` in CI is blind between
builds, which is exactly when most CVEs land.

## The honest limitation

Snyk is a **SaaS**. That has real consequences:

| Consequence | How it is handled here |
|---|---|
| a token is required, and it is a credential | injected from CI variables / a secret store; never in the repo, never in the scanner image |
| the dependency tree is uploaded | the `monitor` step runs only on the default branch, and only for repos where that is acceptable |
| no token → no scan | the script **fails loudly** rather than reporting "clean"; Trivy is the offline fallback in [`../trivy`](../trivy) |
| air-gapped environments | not usable; Snyk has an on-prem/enterprise option, not modelled here |
| rate limits | `monitor` is per-repo, not per-MR, so the request volume is small |

That is why this repo treats Snyk as *depth on top of Trivy*, not as the only gate:
the pipeline must still work when the SaaS is unreachable.

## Setup

```bash
export SNYK_TOKEN=...            # from your Snyk account, or a service account
snyk auth $SNYK_TOKEN            # or rely on the env var; the CLI reads it
snyk config set org=<org-id>     # pin the org: without it, an unrelated default is used
```

`SNYK_TOKEN` in CI: a **service account** token (not a personal one) — when the person
who created a personal token leaves, the pipeline stops. Snyk orgs support service
accounts on paid plans, which is the correct place for this credential.

## Commands used here

| Command | When | Gate? |
|---|---|---|
| `snyk test --all-projects` | MR, on the changed manifest | yes, `--severity-threshold=high` |
| `snyk test --all-projects --fail-on=upgradable` | release branch | yes — only fail when a *fix exists* |
| `snyk monitor --all-projects` | after merge to main | no; it registers the tree |
| `snyk code test` | MR that touches source files | yes on High |
| `snyk container test app:1.2.3` | after image build | yes, same thresholds |
| `snyk iac test deploy/` | MR touching IaC | yes on High |
| `snyk test --severity-threshold=critical` | hotfix path | only criticals |

`--fail-on=upgradable` is the most useful flag Snyk has and the least used: a High CVE
with no fixed version cannot be resolved by the developer opening the MR, so failing
them on it trains the team to bypass the gate. Gate on "there is an upgrade", ticket
the rest.

## `.snyk` — policy that travels with the repo

`config/.snyk` is the in-repo policy file: ignores with **expiry dates**, patches,
and the language settings. Two rules:

1. Every ignore has `expires:` and a reason string. Snyk stops honouring it after
   that date, so a forgotten exception becomes a finding again.
2. No ignore for a fixable High in runtime scope. If it is fixable, someone fixes it.

```yaml
ignore:
  SNYK-JS-LODASH-567746:
    - '*':
        reason: 'Not reachable: prototype pollution path is a dev-only CLI tool'
        expires: 2027-03-31T00:00:00.000Z
        created: 2025-12-01T00:00:00.000Z
```

## Fix PRs: the actual value

`test` tells you the problem; `monitor` + the Snyk integration's auto-fix PR is what
closes it. Two settings that make it usable rather than noisy:

| Setting | Recommendation |
|---|---|
| fix PRs per repo | enabled, but **one PR per CVE group**, not one per dependency |
| upgrade strategy | `patch` and `minor` automatically; `major` as a ticket, never an auto-PR |
| branch protection | the auto-PR must go through the same CI as a human PR — no bypass |
| dev vs runtime | dev-only dependencies get a ticket, not a blocked pipeline |

## Reading the output: three numbers that matter

`Snyk test` reports per-issue; what a team should track is:

- **upgradable Highs in runtime scope** — the actionable work queue;
- **Highs with no fix** — accepted risk, needs a VEX-style note and a review date;
- **introduced vs resolved per week** — the trend, not the total.

## CI wiring

```yaml
snyk:sca:
  image: snyk/snyk:node-22
  script:
    - snyk auth "$SNYK_TOKEN"
    - snyk test --all-projects --severity-threshold=high --fail-on=upgradable
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
      changes: ["**/package-lock.json", "**/requirements*.txt", "**/go.sum", "**/pom.xml"]
```

Note `changes:` — running a 3-minute SCA scan on a docs-only MR is how a gate gets
disabled. Scope it to the manifest changes.

## Failure modes worth recognising

| Symptom | Cause | Fix |
|---|---|---|
| `SNYK_TOKEN` missing | no credential in CI | the script exits 2 with an explicit message; do not add `allow_failure: true` |
| "Org not found" | token's org differs from `snyk config` | pin the org id explicitly |
| `test` passes, `monitor` fails | monitor needs write scope | separate token scopes (read for test, write for monitor) |
| 200 findings on first run | no baseline | `--fail-on=upgradable` + a triage sprint; do not start with everything blocking |
| findings differ from Trivy | different DBs and severity scorings | reconcile via the SBOM purl, see [`../docs/findings-policy.md`](../docs/findings-policy.md) |
| pipeline slow | `--all-projects` scans node_modules too | respect `.gitignore`, add `.snyk` excludes, or scope `--file=` |
