# 02 — Repository layout: the exact list, URLs and policies

This is the inventory `config/repos.groovy` creates. Names are part of the contract:
CI references them, so renaming a repository is a breaking change.

## The list

| Repo | Kind | Format | Upstream / purpose | Writable by |
|---|---|---|---|---|
| `maven-central` | proxy | maven2 | `https://repo1.maven.org/maven2/` | nobody |
| `maven-releases` | hosted | maven2 | our released JARs (immutable) | CI release job |
| `maven-snapshots` | hosted | maven2 | branch builds, overwritable | CI build job |
| `maven-public` | group | maven2 | `maven-releases` → `maven-snapshots` → `maven-central` | nobody |
| `npm-proxy` | proxy | npm | `https://registry.npmjs.org` | nobody |
| `npm-hosted` | hosted | npm | `@platform/*` private packages | CI release job |
| `npm-group` | group | npm | `npm-hosted` → `npm-proxy` | nobody |
| `pypi-proxy` | proxy | pypi | `https://pypi.org` | nobody |
| `pypi-hosted` | hosted | pypi | internal wheels/sdists | CI release job |
| `pypi-group` | group | pypi | `pypi-hosted` → `pypi-proxy` | nobody |
| `docker-hosted` | hosted | docker | images built in CI | CI build job |
| `docker-proxy` | proxy | docker | `https://registry-1.docker.io` (`:5005`) | nobody |
| `docker-k8s` | proxy | docker | `https://registry.k8s.io` (`:5001`) — kubespray / kubeadm images | nobody |
| `docker-quay` | proxy | docker | `https://quay.io` (`:5002`) — calico, etcd | nobody |
| `docker-ghcr` | proxy | docker | `https://ghcr.io` (`:5003`) | nobody |
| `docker-gcr` | proxy | docker | `https://gcr.io` (`:5004`) — legacy paths | nobody |
| `raw-uploads` | hosted | raw | fixtures, binaries, tarballs | CI + developers |

Two group-order decisions with security consequences:

1. **`npm-group` lists `npm-hosted` first.** A package published internally always
   wins over the same name upstream — the standard defence against dependency
   confusion.
2. **`maven-public` lists releases before snapshots.** A release build can never
   accidentally resolve a snapshot with the same coordinates.

## URLs clients use

| Format | URL |
|---|---|
| maven | `https://nexus.lab.internal:8443/repository/maven-public/` (resolve) / `.../maven-releases/` (deploy) |
| npm | `https://nexus.lab.internal:8443/repository/npm-group/` |
| pypi | `https://nexus.lab.internal:8443/repository/pypi-group/simple` |
| docker | `nexus.lab.internal:5000/docker-hosted/<image>` (port mode) **or** `https://nexus.lab.internal:8443/repository/docker-hosted/<image>` (path mode) |
| raw | `https://nexus.lab.internal:8443/repository/raw-uploads/` |

## Docker: port mode or path mode

| Mode | How | Trade-off |
|---|---|---|
| **port mode** (recommended) | a dedicated connector on 5000, `stream` proxy in nginx | clean `host:port/image` references; needs a TCP passthrough in the proxy |
| **path mode** | `.../repository/docker-hosted/` as the registry URL | one TLS name and one port; some tooling dislikes registry URLs with paths |
| subdomain mode | `docker.lab.internal` → repo | cleanest for clients, needs wildcard DNS + cert |

This repo ships **port mode** (`config/nginx-nexus.conf` has the `stream` block) and
documents path mode as the fallback. What it does *not* do is expose the Docker
connector directly to the internet — a registry without auth is a public read of
everything you pushed.

## Disk math (plan for the cache, not the average)

| Repo | Expected size | Retention policy |
|---|---|---|
| `maven-central` | 80–150 GiB (a real JVM project set) | keep last 2 years of requested versions; drop unused after 180 days |
| `npm-proxy` | 20–40 GiB | 90 days since last download |
| `pypi-proxy` | 30–60 GiB | 180 days since last download |
| `docker-proxy` | 100–300 GiB | 30 days since last download, keep tagged base images |
| `docker-hosted` | 50–200 GiB (grows with every build) | keep last 10 per image, delete untagged after 14 days |
| `maven-releases` + `npm-hosted` + `pypi-hosted` | 10–50 GiB | **never auto-delete**: this is the record of what shipped |
| `raw-uploads` | depends | 90 days, unless a ticket says otherwise |

Total budget in this design: **500 GiB local**, which fits with the policies above
plus headroom for compaction. If the docker side grows past that, move the
`docker-*` blob store to S3 (`object-storage/silo/`) instead of growing the node — that keeps the
cache off the node's failure domain.

## Cleanup policies

| Policy | Applied to | Criteria |
|---|---|---|
| `cache-90d` | `npm-proxy`, `pypi-proxy` | last downloaded > 90 days, not in a group's pinned set |
| `cache-180d` | `maven-central` | last downloaded > 180 days |
| `docker-untagged-14d` | `docker-hosted` | untagged manifests older than 14 days |
| `docker-cache-30d` | `docker-proxy` | last downloaded > 30 days |

Cleanup policies only *mark* assets; **`Compact blob store` is what frees the
space.** Two tasks that must both be scheduled, in that order.

## Routing rules (optional, powerful, easy to misuse)

| Rule | Purpose |
|---|---|
| `block-known-vulnerable` | matcher on `org/apache/log4j/**` older paths → `blocked`, with the ticket number in the rule description |
| `internal-first` | force `@platform/**` (npm) and `com/acme/**` (maven) to the hosted repo before any proxy |
| `no-snapshots-in-public` | deny `*-SNAPSHOT` from the group URL outside working hours |

A routing rule that is wrong does not error — it silently redirects. Keep them few,
version them in `config/repos.groovy`, and test with `nexus-verify-cache.sh` after
every change.

## Naming rules for this platform

- format prefix first (`maven-`, `npm-`, `pypi-`, `docker-`, `raw-`), kind suffix
  second (`-proxy`, `-hosted`, `-group`): a reader knows both from the name.
- no environment in the name (`-prod`, `-staging`): environments differ by
  credentials and CI variables, not by repository.
- hosted repos are append-only; if a version must change, publish a new one.

## What is deliberately absent

| Missing | Why |
|---|---|
| `apt-proxy` / `yum-proxy` | Pro edition in most versions; VMs use the distro mirrors over a caching proxy |
| `helm-proxy` | same edition caveat; charts are mirrored into `raw-uploads` if needed |
| a `raw` repo per team | one shared repo with prefixes is easier to audit than twenty |
| a public anonymous group | anonymous read on a proxy is convenient and leaks your dependency graph; keep it off |
