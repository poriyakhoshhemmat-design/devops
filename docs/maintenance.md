# Maintenance — how a template stays useful

This is a **template**, not a finished deployment. It gets copied, cut down, and pointed at a
real environment, where the environment wins every argument. What keeps it useful is not that
the configs are perfect — they are not, and they are meant to be changed — but that nobody has
to guess what a file was for.

The rule that governs all of it: **when reality and the repo disagree, change the repo.**

---

## When you copy this into a real environment

Do these in order, because each one changes the files the next one touches.

| Step | What to settle |
|---|---|
| 1. Address plan | Real subnets, the VIP, the DNS zone. Every other file assumes `10.10.10.0/24` as an example; changing it is a search-and-replace over the section you picked, not the whole repo |
| 2. Registry | Replace `nexus.lab.internal:5001-5005` with your real registry. The five-proxy layout (one per upstream) is the part worth keeping even if the hostnames change |
| 3. Versions | Every pin is a decision with a date: `helm/helmfile.yaml`, the kubespray `v2.26.0`, `KUBERNETES_VERSION` in the kubeadm configs, provider constraints in the Terraform. Bump them together, not one at a time |
| 4. Secrets | Every `*.env.example`, `*.tfvars.example` and `galera-secrets.example.cnf` has a real counterpart that must never be committed. This is the step people skip |
| 5. Sizing | These values are production-shaped, not minimal: 3 control planes, 3-node replica sets, 8Gi Vault pods. On a small host, cut replicas *and* say in the file what you cut |

Then delete the sections you are not using. A template that keeps thirteen alternatives is
harder to read than the three you actually run — and the deletions are the honest documentation
of what your environment is.

## Monthly (~20 minutes)

```bash
# has a secret slipped into a diff, the worktree, or the history?
gitleaks detect --source . --config devsecops/secrets/gitleaks.toml --redact
gitleaks dir . --config devsecops/secrets/gitleaks.toml --redact

# do the cloud modules still describe the provider you actually have?
cd aws/terraform/environments/prod && tofu init -backend=false && tofu validate
cd ../../../gcp/terraform/environments/prod && tofu init -backend=false && tofu validate
```

Then the part that is not a command: **read one section README and try to follow it.** If a step
assumes something that only exists in your head — a hostname, a credential, a node that is
already joined — write it down. That is the maintenance this repository actually needs.

## Quarterly (~1 hour)

| Task | Why |
|---|---|
| **Version review** — the five pins above | a pinned version is a decision with a date, and the date is what expires. Upstream EOL is not an event anyone tells you about |
| **CVE sweep** — `trivy fs .`, or the image scan in `devsecops/sast/trivy` | the scanner tells you when its database could not load. Believe it: an unscanned result is not a clean result |
| **Restore drill** — one database, one bucket, one snapshot, into a scratch environment | a backup that has never been restored is a hypothesis, not a backup. `relational/runbooks/restore-drill.md` is the script |
| **Runbook read-through** — pick one, read it as if at 03:00 | the runbooks are the only artefact that cannot be exercised by a command, so they are the only one that silently rots |
| **Field notes** — did anything break since the last entry? | `docs/field-notes.md` is the document that makes the rest credible, because it is the one that admits what went wrong |

## Yearly (or when a certificate is about to expire)

| Task | Why |
|---|---|
| **Certificate inventory** — `kubeadm certs check-expiry`, TLS secrets in the Helm values | Kubernetes certificates live one year. Nothing in this repository renews them for you |
| **Rotate every credential it has ever referenced** — Nexus, Vault, S3 keys, WireGuard PSKs | the point is not that they leaked; it is that an unrotated credential has an unbounded lifetime |
| **Prune** — delete the weakest section rather than adding a fourteenth | breadth stops being an asset once nobody reads it |

## Why the files are shaped this way

1. **One decision per file, and the reason next to it.** That is why the Helm values files carry
   a comment above every non-default value: the comment is the only thing that survives the
   person who set it.
2. **Topology before product.** `single-node/` then `cluster/`, `standalone` then `replication`
   then `replicaset`. A reader who picks the topology first cannot accidentally deploy a
   three-node cluster to a laptop.
3. **The rejected option is written down.** `docs/decisions/` and the "when this is the wrong
   tool" rows exist because the next engineer will otherwise re-open a settled question.
4. **Runbooks in plain order.** Numbered steps that name the command, the expected output, and
   what to do when it is not that.

## When you stop maintaining it

Say so in the README, in one line, with the date. A template that silently stopped being current
is worse than one that says so — and the pinned versions are the first thing that will be wrong.
