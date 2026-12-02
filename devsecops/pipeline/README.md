# pipeline — the reference CI graph

`security-pipeline.gitlab-ci.yml` is a complete, runnable-shaped `.gitlab-ci.yml` that
wires every control in this section into one order. It is deliberately not a component:
the *order* is the content, and a component would hide it.

## The order, and why each step sits where it does

| # | Stage | Job | Why here |
|---|---|---|---|
| 1 | `secrets` | gitleaks, full history | seconds to run, and the only finding that is already a live incident |
| 2 | `sca` | Trivy fs + Snyk, `changes:`-scoped | 1–2 min, and only meaningful when a manifest changed |
| 3 | `sast` | SonarQube with `qualitygate.wait` | 3–5 min; needs tests+coverage to have run first |
| 4 | `build` | docker build + push by digest | nothing to scan until the image exists |
| 5 | `image` | Trivy image on the pushed digest | the OS packages, which the lockfile cannot tell you about |
| 6 | `supply-chain` | syft SBOM → cosign sign → cosign attest | must happen before the image is deployable |
| 7 | `dast` | ZAP baseline (branch) / full (schedule) | needs a running target; passive on the branch, active on a schedule |
| 8 | `policy` | `cosign verify` with the identity regexp | proves admission will accept it, before the deploy does |

## Three decisions worth copying

**1. `changes:` on the dependency scans.** A 3-minute SCA on a docs-only MR is how a
gate gets skipped. The manifest list is explicit so a new ecosystem is a deliberate
addition.

**2. The report is an artefact even when the job fails.** `artifacts: when: always`.
Triage should never need a re-run — the failing run already contains the finding, the
file, and the line.

**3. DAST is split into baseline (branch) and full (schedule).** Passive scanning is
safe on every merge; active scanning sends exploit payloads, writes data, and can
trigger real emails. It belongs in a maintenance window with a scope file that names who
authorised it (`dast/docs/authorized-testing.md`).

## What this pipeline does not do

| Missing | Why | Where it belongs |
|---|---|---|
| admit-time enforcement | CI cannot reject a pod | `devsecops/policy/` (Kyverno) |
| runtime detection (Falco, Tetragon) | a different discipline, needs a kernel hook | cluster security, not CI |
| secret rotation | detecting is CI; rotating is an incident process | `devsecops/secrets/README.md` |
| licence compliance | needs a legal position before a gate | flip `license.full` in the Trivy config once decided |

## Adapting it

| Your setup | Change |
|---|---|
| GitHub Actions | each job maps 1:1 to a step; `needs:` becomes `needs:` between jobs, `rules:` becomes `on:` + `if:` |
| no SonarQube server | drop `sast-sonar`, keep `snyk code test` as the SAST gate |
| no registry signing | drop steps 6–8, and accept that "we scan our images" is the whole story (it is a common, honest choice) |
| monorepo with many services | move `changes:` to per-service path filters, and keep one `policy-verify` per image |
