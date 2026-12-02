# Maintenance — how this repository stays true

A repository of this size rots in three specific ways, and each has a cheap, mechanical
check. This page is the loop, not the philosophy: what to run, how often, and what "green"
means. It exists because the alternative — reading 18k lines of prose once a year — does not
happen.

The rule that governs all of it: **when a check goes red, either fix the code or fix the
claim. Never soften the check.**

---

## Every push (automatic)

`.gitlab-ci.yml` runs these; nothing below needs a human.

| Job | Catches |
|---|---|
| `docs:references` | a rename that left a link behind — the failure mode that produced 113 dead links on the first run |
| `lint:shellcheck` | 58 scripts, `-S warning` |
| `lint:yaml` | a file that will not parse |
| `validate:python-gates` | the 8 config checkers (helm charts, kubespray contract, groovy, ELK, Zabbix, SAST, DAST, devsecops) |
| `validate:kubeadm-configs` | kubeadm config drift against the pinned binary |
| `validate:kubeconform` | 36 manifests against the pinned Kubernetes version |
| `validate:cloud-aws` / `validate:cloud-gcp` | `tofu validate` against the real providers — a renamed attribute in a module |
| `render:helm` / `render:compose` / `render:terraform` | `allow_failure`, with the reason in the file |

Locally: `pre-commit install` runs the same set plus `gitleaks`.

## Monthly (~20 minutes)

```bash
# 1. is the secret gate still green, over the whole history and the worktree?
gitleaks detect --source . --config devsecops/secrets/gitleaks.toml --redact
gitleaks dir . --config devsecops/secrets/gitleaks.toml --redact

# 2. has anything drifted from its pin?
helm/scripts/check-charts.py                       # exact versions, ordering, registry
kubernetes/kubespray/scripts/check-offline-contract.py
cd aws/terraform/environments/prod && tofu init -backend=false && tofu validate
cd gcp/terraform/environments/prod && tofu init -backend=false && tofu validate

# 3. documentation links still resolve (and tell you which rename you forgot)
python3 scripts/check-refs.py --verbose
```

Then the part that is not a command: **open `docs/verification.md` and check it is still
honest.** If something moved from "reviewed" to "executed", change the row. If something was
executed once and no longer can be, say so. That page is only worth what its weakest row is
worth.

## Quarterly (~1 hour)

| Task | Why |
|---|---|
| **Version review** — every pin in `helm/helmfile.yaml`, `kubernetes/kubespray/`, the kubeadm `KUBERNETES_VERSION`, the Terraform provider constraints | a pinned version is a decision with a date; the date is what expires. Upstream EOL is not an event you are told about |
| **CVE sweep** — `trivy fs .` (needs the vulnerability DB; the script says when it could not load it) | the degraded mode is called out by the script, not silently passed |
| **Restore drill, on paper or in a scratch account** — one database, one bucket, one snapshot | a backup that has never been restored is a hypothesis (`aws/docs/04-data.md`, `gcp/docs/04-data.md`) |
| **Runbook read-through** — pick one, read it as if at 03:00, note the step that assumes context a tired person does not have | the runbooks are the only artefacts that cannot be tested by a command |
| **Field notes** — did anything break since the last entry? Add it, with the gate that now catches it | this is the document that keeps the repository honest as it ages |

## Yearly (or when a certificate is about to expire)

| Task | Why |
|---|---|
| **Certificate inventory** — `kubeadm certs check-expiry` on any real cluster built from this; TLS secrets in the Helm values | the Kubernetes certificates live one year, and nothing in this repository renews them for you |
| **Rotate every credential this repository has ever referenced** — Nexus, Vault, S3 keys, PSKs | the point is not that they leaked; it is that an unrotated credential has an unbounded lifetime |
| **Prune** — delete the weakest section rather than adding a fourteenth | breadth stops being an asset once nobody reads it |

## What "efficient over time" actually means here

Four mechanisms, and they are the reason this repository has not already drifted:

1. **A gate per claim.** A claim with no command behind it is deleted, not hedged. This is
   why the section READMEs end with commands rather than adjectives.
2. **One checker per class of mistake.** `check-refs` for paths, `check-charts` for pins,
   `check-offline-contract` for the three-file table, `check-kubeadm-configs` for the config
   API. Each exists because the mistake happened at least once and was found by reading.
3. **A ledger of what did not run.** `docs/verification.md` makes the honest answer cheap to
   maintain; keeping a secret is what is expensive.
4. **Additions cost a gate.** A new section that cannot be validated gets documented as
   "reviewed only" or not added. That constraint is what keeps 13 sections from becoming 30
   folders of unverifiable YAML.

## When you stop maintaining it

Say so in the README, in one line, with the date. An abandoned repository that claims to be
current is worse than an abandoned one that says it is — and the pinned versions are the
first thing that will be wrong.
