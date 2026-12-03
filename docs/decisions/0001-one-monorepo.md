# 0001 — one monorepo, one directory per topic

**Status:** accepted · **Date:** 2026-12

## Context

Eleven distinct areas: Kubernetes, Helm, databases, three observability stacks, DevSecOps,
Nexus, object storage, Proxmox, Terraform/Ansible, CI templates. Each could be its own
repository. The audience is whoever picks this up next — a colleague taking over, or a
future me who has forgotten why a decision was made.

## Decision

One repository. One directory per topic, each with a README that stands alone (problem,
design, the failure modes, how it is validated).

## Alternatives rejected

| Option | Why not |
|---|---|
| **one repo per topic** | 11 repos with 1–20 files each, all with a thin README, is the shape of a tutorial collection. It also hides the part that matters: these components reference each other (Helm charts deploy the databases, Nexus serves the clusters) |
| **one repo, one giant README** | 15k lines in one file is unreadable; and no per-section gate can run against it |
| **a repo per "stack" (prometheus, elk, zabbix)** | that is what this started as, and it produced three repos whose READMEs repeated each other. Merged, with the comparison table doing the work instead |
| **a blog / gist** | no executable checks, no CI, no diff history |

## Consequences

Good: the cross-references are real (`helm/` deploys what `relational/` and `nosql/` define; the Nexus
proxy contract is checked against the kubeadm and kubespray inventories). One `validate`
entry point, one CI pipeline, one changelog.

Bad: **depth is buried under breadth.** A reviewer who wants the Kubernetes work has to walk
past Nexus, Proxmox and object storage first. Mitigated by `docs/reading-paths.md` and by the
root README's table, but it is a real cost of this decision.

Bad: 442 files in one tree means a `grep` is a survey, not a lookup.

## Revisit if

The repo grows past ~800 files, or a component starts needing its own release cadence and
issue tracker (that component has become a product, and a product needs its own repo).
