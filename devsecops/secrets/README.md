# secrets — detection is easy, rotation is the job

A committed credential is not a scanning finding. It is a **live incident**: the key is
in every clone, every CI cache, every laptop that ran `git pull`, and possibly in a
stranger's scan of public GitHub. The scanner's job is to shorten the time to a rotation,
not to close a ticket.

## The order, and it is not negotiable

```
1. ROTATE the credential        (revoke, issue new, deploy)
2. Confirm the old one fails    (a curl with the old key returning 401)
3. Investigate                   (what did it reach? audit logs, not git blame)
4. Postmortem                    (how it got committed, what gate would have stopped it)
5. Clean up history              (optional, slow, and never a substitute for step 1)
```

Rewriting git history does not un-leak anything. If the credential worked for an hour,
assume it was used.

## What is committed here

| File | Is |
|---|---|
| `gitleaks.toml` | the detection config: default ruleset + the allowlist this repo needs (fake keys in docs, test fixtures) |
| `.pre-commit-config.yaml` | gitleaks on every commit + a Trivy secret scan on staged files |

Why a config at all: the default gitleaks ruleset flags the placeholder keys that
documentation *must* contain (`<COLO_PRIVATE_KEY>`, `change-me`, example tokens). An
allowlist tuned to those specific patterns keeps the rule set on for everything else —
which is the opposite of disabling the scanner because it was noisy.

## Pre-commit, and why it is not enough

A pre-commit hook only runs when someone commits from a machine with the hook installed.
The CI job in `pipeline/security-pipeline.gitlab-ci.yml` runs `gitleaks detect` on the
**full history**, which is the only place a removed secret still exists. Both are
needed: the hook for speed and a clear local message, CI for the guarantee.

```bash
pip install pre-commit && pre-commit install      # once per clone
pre-commit run --all-files                        # what CI will do
```

## Blast radius, by credential type

| Credential | Reachable in one step | Rotate |
|---|---|---|
| cloud access key | every resource that key's role allows | immediately, and audit `CloudTrail` |
| database password | the data | immediately; check connection logs for new sources |
| CI token / PAT | the repos and pipelines it can write | immediately; check for new pipelines, deploy keys, webhooks |
| registry token | push **and overwrite** images → supply chain | immediately, and re-sign; treat deployed images as suspect |
| SSH deploy key | every host that trusts it | immediately; rotate `authorized_keys` fleet-wide |
| signing key (non-keyless) | forged signatures | immediately; re-sign all artefacts, revoke the old key |
| KMS / encryption key | the ciphertext it protects | never rotate without a re-encryption plan — this one is a project |

Note the registry row: a leaked push credential is a supply-chain compromise, not a repo
problem. If it could overwrite an image, every deployment since is suspect, which is
exactly what `supply-chain/` exists to detect.

## Where secrets should live (in order of preference)

| Store | Use | Rotation |
|---|---|---|
| cloud secret manager / Vault + External Secrets Operator | the default | automatic, by TTL |
| CSI secret store (mounted, never a Secret object) | when you want no `Secret` in etcd | automatic |
| Sealed Secrets (ciphertext in git) | GitOps without a store | manual re-seal |
| **not** base64 in a committed `Secret` | never | n/a — it is one `jsonpath` away |

`k8s-platform/production/06-security/hardened.yaml` has the ExternalSecret form; this
directory is about what happens when something slips through anyway.

## Postmortem questions that are actually useful

1. Which gate would have caught this, and why did it not run? (no hook, no CI, `allow_failure`)
2. How long was the credential valid, and what did it reach? (audit logs, not memory)
3. Was the leak in a public place? (then assume compromise, not exposure)
4. Did the same commit introduce a second credential? (scanners find one per rule; read the diff)
