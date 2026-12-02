# Security policy

This repository is a **reference implementation**: it contains no running service, no hosted
endpoint and no customer data. That makes the interesting security question narrower than
usual — but not trivial.

## Reporting a real problem

Use **GitHub's private vulnerability reporting** on this repository
(Security → Report a vulnerability). Do not open a public issue for anything that could be
exploited before it is fixed.

If private reporting is unavailable to you, an issue that says only *"I have a security
report, please open a private channel"* — with no detail — is acceptable.

**What I will do:** acknowledge within a few days, tell you whether it is in scope, and credit
you in the fix unless you prefer otherwise. There is no bug bounty; this is a personal
repository, and pretending otherwise would be misleading.

## In scope — things worth reporting

| Kind | Example |
|---|---|
| **A real credential committed** | an actual access key, private key or token anywhere in the history. `gitleaks detect` covers this, but a human finding what a rule missed is exactly the report I want |
| **A guard rail that does not guard** | an SCP, org policy or bucket policy in `aws/` or `gcp/` that reads as enforcement but is a no-op, or can be bypassed by the principal it is meant to constrain |
| **A gate that passes when it should fail** | a checker in the repository that reports `ok` on broken input — the failure mode this whole repository is organised against |
| **A runbook step that would make an incident worse** | a failover, restore or containment procedure with a destructive step in the wrong order |
| **A documented default credential presented as safe** | a `lab-*` password in a compose file that someone could reasonably deploy |

## Out of scope

- Vulnerabilities in the upstream projects this repository configures (Kubernetes, Helm
  charts, Vault, PostgreSQL, …). Report those upstream; I will take the version bump.
- Findings that require access this repository does not grant — there is no cluster, no
  account and no Nexus behind these files.
- Missing hardening in a **lab-only** stack where the README already states the trade
  (e.g. `observability/elk-stack` disables TLS on the HTTP layer and says so).
- Generic scanner output with no exploitability argument. "Trivy says HIGH" without the
  path to impact is a version bump, and there are hundreds of them.

## What is deliberately in this repository

Some values look like secrets and are not. They are listed in
[`devsecops/secrets/gitleaks.toml`](devsecops/secrets/gitleaks.toml) with the reason for each:

- `<PLACEHOLDER>` tokens in documentation and configs
- `lab-*` passwords in single-node database stacks, named as lab values
- kubeadm's own documented example bootstrap token (`abcdef.0123456789abcdef`)
- credential values that are only *shell variable expansions* (`"${NEXUS_PASS:-}"`), where
  nothing is in the file to leak

If you find one of those being used as if it were real — in an example that someone would
plausibly copy into production — that **is** in scope, and it is the report I most want.

## Supported versions

There are no releases and no supported versions. The repository tracks `main`; the pinned
versions in `helm/helmfile.yaml`, `kubernetes/kubespray/`, and the Terraform provider
constraints are the support statement, and they are reviewed on the cadence in
[`docs/maintenance.md`](docs/maintenance.md).
