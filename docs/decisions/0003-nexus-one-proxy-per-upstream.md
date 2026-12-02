# 0003 — one Nexus docker proxy per upstream registry

**Status:** accepted · **Date:** 2026-12

## Context

The clusters are offline: no node can reach `registry.k8s.io`, `quay.io`, `ghcr.io`,
`gcr.io` or `docker.io`. Nexus sits in the lab and proxies them. The obvious design is one
"docker proxy" repository pointing at Docker Hub, or a single proxy with rewrite rules.

## Decision

Five separate docker proxy repositories, one per upstream, each on its own port, with the
path layout preserved:

| Port | Upstream | What needs it |
|---|---|---|
| 5001 | `registry.k8s.io` | kubeadm images, pause, etcd, coredns, Calico's k8s images |
| 5002 | `quay.io` | Calico, Prometheus Operator, Vault, CloudNativePG |
| 5003 | `ghcr.io` | kube-vip, external-secrets, Grafana, Strimzi |
| 5004 | `gcr.io` | legacy operators |
| 5005 | `docker.io` + a hosted repo | `library/*`, app images, our own builds |

## Alternatives rejected

| Option | Why not |
|---|---|
| **one proxy → Docker Hub** | covers `library/nginx` and nothing else. `registry.k8s.io/kube-apiserver` is not on Docker Hub under any path |
| **one proxy + path rewrite** | the proxies' layouts are incompatible; a rewrite rule is invisible in `kubectl describe pod`, so a pull failure becomes archaeology |
| **a pull-through cache with a shared hostname** | one endpoint, one TLS cert, one rate limit — and no way to tell which upstream a 403 came from |
| **pre-seeding images into a hosted repo, no proxies** | works, and rots: every new tag needs a human. Proxies give a cache that fills itself on first use |

## Consequences

Good: the image path in a manifest is the upstream path with the host changed, so it is
obvious where it came from. An unreachable proxy is diagnosable per-port. The five ports
appear once in `containerd.toml`, once in nginx `stream`, once in `offline.yml` — and
`check-offline-contract.py` asserts those three agree, because three copies of a table drift.

Bad: five listeners in nginx, five roles in Nexus, five ports to firewall and document. That
is real configuration, not elegance.

Bad: `imageRepository` in kubeadm assumes one registry for all control-plane images. It works
because `registry.k8s.io` really does hold them all — but a CNI image from `quay.io` still
needs its own explicit path in the manifest. There is no single switch, and
`kubernetes/kubeadm/docs/08-offline-nexus.md` says so.

## Revisit if

Nexus gains first-class support for mapping one endpoint to multiple upstreams (it has been
"planned" for years), or a registry mirror protocol that clients negotiate (containerd's
`hosts.toml` already allows per-registry mirrors — which is why this design is invisible to
the client and works).

## Related

`nexus/docs/02-repository-layout.md` (the inventory), `kubernetes/kubeadm/docs/08-offline-nexus.md`
(the five places an image URL comes from), `kubernetes/kubespray/scripts/check-offline-contract.py`.
