# Decision records

Short records of the choices that shaped this repository, in the form
**status → context → decision → alternatives rejected → consequences → what would make me
revisit it**.

They exist because the interesting part of infrastructure is not what was built, it is what
was rejected and why. A README can only show the result; these show the reasoning — which is
the part an incident review, a handover, or a design discussion actually needs.

| # | Decision | Status |
|---|---|---|
| [0001](0001-one-monorepo.md) | one monorepo, one directory per topic | accepted |
| [0002](0002-helm-values-only.md) | Helm as values only, never vendored charts | accepted |
| [0003](0003-nexus-one-proxy-per-upstream.md) | one Nexus docker proxy per upstream registry | accepted |
| [0004](0004-databases-split-by-topology.md) | databases split by topology, not by engine | accepted |
| [0005](0005-stacked-etcd-three-control-planes.md) | stacked etcd, three control planes | accepted |
| [0006](0006-kubeadm-and-kubespray.md) | keep both install paths, documented differently | accepted |
| [0007](0007-manifests-named-by-concern.md) | manifests named by concern, not by environment | accepted |
| [0008](0008-dated-path-scoped-suppressions.md) | scan suppressions are dated and path-scoped | accepted |
| [0009](0009-relational-vs-nosql.md) | relational and nosql are two sections, not one `databases/` | accepted, partly supersedes 0004 |

The pattern in every one of these: the rejected option was cheaper today. That is usually
why it was rejected.
