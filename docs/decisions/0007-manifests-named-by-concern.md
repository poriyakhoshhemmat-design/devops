# 0007 — manifests named by concern, not by environment

**Status:** accepted (supersedes the original `production/` naming) · **Date:** 2026-12

## Context

The reference manifest set was originally `kubernetes/production/01-workloads …
09-autoscaling`. Two things were wrong with that, and both were pointed out by the person
reading the repo rather than by any check:

1. `production/` describes an **environment**, but nothing in the directory is specific to
   one. The same objects go to staging with different overlays.
2. The `01…09` prefixes imply an **apply sequence**. Most of it is not sequential —
   `autoscaling` is not "step 9 after observability", it is a different concern that happens
   to have been written ninth.

## Decision

`kubernetes/manifests/<concern>/` — `workloads`, `ha`, `routing`, `rbac`, `netpol`,
`security`, `storage`, `observability`, `autoscaling`. No numbers. The ordering that *is*
load-bearing lives in a table in the README, where it can be explained instead of encoded in
a filename.

## Alternatives rejected

| Option | Why not |
|---|---|
| **keep `production/`, rename the rest** | the name still lies about the contents, and it invites a `staging/` sibling that would duplicate 90% of the files |
| **keep the numbers, drop "production"** | still implies a sequence that only exists for the first six entries, and renumbering on insertion is exactly the kind of churn that breaks links |
| **`examples/`** | "example" reads as "not the real thing". These are the objects a service actually needs, and several directories are referenced from the Helm values and the RBAC suppressions |
| **`reference/`, `library/`, `catalog/`** | all describe the *form* rather than the *content*. `manifests/` says what they are; the subdirectory says what for |

## Consequences

Good: a reader can jump to the concern they have. Nothing implies that `autoscaling` must be
applied after `observability`.

Good: it made the ordering argument explicit, and the resulting table is better documentation
than the numbering ever was — the numbering silently asserted an order that was partly wrong
(five of nine are order-free).

Bad: the rename broke links in 11 files, including three READMEs outside the Kubernetes
section. That was caught by reading, not by a gate — which is precisely what
`scripts/check-refs.py` and `docs:references` in CI now exist to prevent (see
`docs/field-notes.md` #11).

Bad: "manifests" is generic. In a repo with manifests for proxmox, Nexus and Velero, the
path `kubernetes/manifests/` is unambiguous only because of its parent. Acceptable.

## Related

`kubernetes/manifests/README.md` (the ordering table), `docs/decisions/0001-one-monorepo.md`
(the breadth cost this naming makes slightly better).
