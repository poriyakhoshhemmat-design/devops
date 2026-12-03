# trivy — the scanner that always works

Trivy is the baseline of this section: one static binary, no account, no SaaS, and
it answers four questions in one pass — vulnerable dependencies, committed secrets,
misconfigured IaC, and CVEs inside a built image. If a team installs only one
scanner, it is this one.

```
trivy fs      .            # repo: lockfiles, secrets, Dockerfile/k8s/Terraform misconfig
trivy image   app:1.2.3    # layers: OS packages (dpkg/apk/rpm) + language packages
trivy config  deploy/      # IaC only, no lockfiles needed
trivy sbom    app:1.2.3    # CycloneDX/SPDX, the artefact you keep for a year
trivy k8s     --cluster    # live cluster check (optional, needs kubeconfig)
```

## Why it is first in the chain

| Property | Effect here |
|---|---|
| single static binary | runs in any CI image, no JVM, no Node, no Python |
| databases downloaded on demand (or served from cache/OCI) | air-gapped setups work with `--skip-db-update` + a mirrored DB |
| one tool, four scanners | the MR gate has one dependency, not four |
| JSON + SARIF output | feeds GitLab code-quality/SAST reports without a parser |
| SBOM generation | the join key for deduplicating Snyk and Trivy findings |
| Apache-2.0 | no licence conversation |

Limits worth stating: Trivy does **not** do taint analysis of your own code (that is
SonarQube/Snyk Code), and its misconfig checks are rule-based, so they find
"Dockerfile runs as root" but not "this Terraform module has a confused-deputy bug".

## Real run against this repository

Not a sample from a blog post. `trivy fs` (v0.77.0) was run on this monorepo, and it
found eight real misconfigurations — one of them CRITICAL — in the Kubernetes RBAC
written earlier in this repo:

```
$ trivy fs --scanners secret,misconfig --severity CRITICAL,HIGH,MEDIUM .
Total: 8 (CRITICAL: 1, HIGH: 2, MEDIUM: 5)

kubernetes/platform/rbac/team-rbac.yaml (kubernetes)
  KSV-0046 (CRITICAL) ClusterRole 'cluster-viewer' shouldn't manage all resources
  KSV-0053 (HIGH)     Role 'developer' should not have access to pods/exec
  KSV-0056 (HIGH)     Role 'developer' … services/endpoints/networkpolicies
  KSV-0113 (MEDIUM)   Role 'developer' shouldn't manage secrets in namespace 'demo'
  KSV-0042/0048/0049 (MEDIUM)  pods/log delete, workload create, configmap write
kubernetes/apps/base/deployment.yaml (kubernetes)
  KSV-0125 (MEDIUM)   image from an untrusted registry
```

The CRITICAL was real: `cluster-viewer` granted `get/list/watch` on
`resources: ["*"]`, which silently included **every Secret in the cluster**. Three
things were fixed in code rather than ignored:

| Finding | Fix |
|---|---|
| KSV-0046 (CRITICAL) | `resources: ["*"]` → explicit per-group lists with no `secrets`; a wildcard also inherits every future API group without a decision |
| KSV-0113 | removed the `secrets` rule from the `developer` role: the workload reads its own secret through its ServiceAccount |
| KSV-0053 | `pods/exec`, `pods/attach`, `pods/portforward` moved to a `debugger` role that is **not bound** to anyone; binding it is now an explicit, reviewable act |

Re-run: 8 findings → 5, CRITICAL 1 → 0. The five that remain are the *definition* of
a developer role (create workloads, write ConfigMaps, own Services in one namespace)
and they are suppressed with a dated reason in `config/.trivyignore.yaml`, not
switched off. At the gate severity (`CRITICAL,HIGH`) the repository is clean:

```
$ ./scripts/trivy-scan.sh fs ..
==> trivy fs -> ..
  no findings at the configured severity
  total: 0 finding(s)
ok no findings at CRITICAL,HIGH or above
```

Three lessons that shaped the config:

1. **Scan your own infrastructure.** These were my files, written carefully, and one
   of them was a cluster-wide Secret read. A scanner is not for other people's code.
2. **Fix what a rule is right about, suppress what it is wrong about.** KSV-0125
   ("untrusted registry") fires on `ghcr.io`, which *is* the registry here, and 0.77
   has no trusted-registry flag — so it is a dated suppression with the reason
   written down.
3. **Secrets are a separate verdict.** The `secret` scanner found nothing here; when
   it finds something the answer is "rotate", never "ignore entry".

## Config: `config/trivy.yaml`

| Setting | Value | Reason |
|---|---|---|
| `scan.scanners` | `vuln,secret,misconfig` | one pass, four questions |
| `severity` | `CRITICAL,HIGH` | Medium/Low are reported nightly, not gated |
| `exit-code` | `1` | a gate that does not fail is documentation |
| `ignore-unfixed` | `true` **in the MR gate only** | no fixed version = nothing the author can do in this MR |
| `format` | `json` to an artefact, `table` to the log | humans read one, CI reads the other |
| `cache.dir` | `/cache/trivy` | a mounted cache makes a scan ~40 s instead of minutes |
| `db.skip-update` | `false` normally, `true` with a mirrored DB | air-gapped hosts cannot reach GHCR |
| `misconfiguration.include-non-failures` | `false` | only real failures |

`--ignore-unfixed` deserves the emphasis above: it is right for "what can the author
fix right now" and *wrong* for "what is our exposure". So the nightly job runs it
off, and the two reports are not the same report.

## Suppressions that expire: `config/.trivyignore.yaml`

```yaml
misconfigurations:
  - id: DS002
    paths:
      - "observability/prometheus-stack/docker-compose.yml"
      - "relational/*/*/docker-compose.yml"
      - "nosql/*/*/docker-compose.yml"
    statement: "lab templates: image tags are placeholders by design"
    expired_at: 2027-06-30
```

Three fields, all required: **what**, **why**, **until**. Trivy ignores an expired
entry automatically, which is the only suppression mechanism in this section that
cannot rot silently.

## Gating recipes

| Context | Command | Behaviour |
|---|---|---|
| pre-commit | `trivy fs --scanners secret --exit-code 1 .` | fast (no DB download for secrets) |
| MR | `./scripts/trivy-scan.sh fs .` | blocking on CRITICAL/HIGH with a fix |
| image build | `./scripts/trivy-scan.sh image app:$CI_COMMIT_SHORT_SHA` | blocking; also emits SBOM |
| nightly | `trivy fs --ignore-unfixed=false --format json` | ticket generation, not a gate |
| air-gapped | `--skip-db-update --offline-scan` with a pre-mirrored DB | same results, no egress |

## SBOM: the artefact nobody keeps until they need it

```bash
trivy image --format cyclonedx --output sbom.cdx.json app:1.4.2
trivy sbom sbom.cdx.json --severity CRITICAL,HIGH     # re-scan an old SBOM later
```

Why it matters: when a CVE lands six months after you shipped, the SBOM answers "are
we affected?" without rebuilding or guessing. Keep it next to the image tag in the
registry (or in the silo), and make the file part of the release artefact set.

## CI wiring

The `ci-templates/templates/security-scan` component already runs Trivy with a failing
threshold; this directory adds the tuned config and the SBOM step:

```yaml
include:
  - component: $CI_SERVER_FQDN/poriyakhoshhemmat-design/ci-templates/security-scan@1.0.0
    inputs:
      image_ref: "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA"
      severity_threshold: "HIGH,CRITICAL"
```

## Failure modes worth recognising

| Symptom | Cause | Fix |
|---|---|---|
| scan takes 8 minutes every run | DB re-downloaded each time | mount `/cache/trivy`, or mirror the DB |
| `UNAUTHORIZED` pulling the DB | rate limit / air-gapped | `--skip-db-update` with a local DB, or an OCI mirror |
| image scan finds nothing but the app clearly has vulnerable deps | the image has no lockfile/OS packages Trivy understands (distroless static binary) | scan the SBOM instead, or the build context |
| same CVE twice (image + fs) | expected | see `../docs/findings-policy.md` dedupe rules |
| `DS002` on every lab file | rule is right, file is a template | scoped, expiring suppression — not `--exit-code 0` |
