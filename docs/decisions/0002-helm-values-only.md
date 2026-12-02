# 0002 — Helm as values only, never vendored charts

**Status:** accepted · **Date:** 2026-12

## Context

13 production releases: ingress-nginx, cert-manager, external-secrets, Vault,
kube-prometheus-stack, Loki, CloudNativePG, cass-operator, Altinity ClickHouse, Strimzi,
Redis, Velero, Argo CD. The usual pattern in a "DevOps portfolio" is `helm create`-style
vendored charts: the upstream chart copied into the repo and edited.

## Decision

`values.yaml` per release, chart versions pinned **exactly** in `helm/helmfile.yaml`, no
chart source in the repo. What is committed is the delta: the ~40–60 lines that differ from
upstream defaults, each with a comment naming the failure it prevents.

## Alternatives rejected

| Option | Why not |
|---|---|
| **vendored charts** | a fork of every upstream chart. You inherit the maintenance of 13 charts and lose their upgrade path; the diff between "yours" and upstream is invisible, so every upgrade is a merge conflict |
| **`helm install` with `--set` flags** | the configuration lives in a shell history or a Makefile, unversioned and unreviewable |
| **Kustomize over upstream manifests** | no templating for the parts that need it (Vault's Raft config, kube-prometheus-stack's selectors), and no version pin with a changelog |
| **values in one big file per environment** | per-chart keys in a global file produce values that are silently ignored when the key path is wrong. Per-chart files put the setting next to its reason |

## Consequences

Good: upgrading is one version string, reviewed as a one-line diff. The reason for each
non-default is in the same file as the value. `check-charts.py` fails a chart with no Nexus
registry reference or fewer than five real settings — i.e. a chart added without thinking.

Bad: **you cannot patch a chart bug in place.** If an upstream template is wrong, the options
are a fork, a post-renderer, or waiting. So far only the first has been needed zero times —
but the exposure is real and stated.

Bad: the cluster needs the chart repositories reachable at deploy time, or a mirrored index.
That is one more thing an offline install must carry (`kubernetes/kubeadm/docs/08-offline-nexus.md`).

## Revisit if

Two or more charts need real patches. At that point a vendored fork of *those* charts, with a
documented patch set, beats living with the bug.
