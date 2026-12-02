# 00 — Concepts: repositories, formats, and what a proxy really is

A repository manager is not a fileserver with a login. The behaviour that matters
is in three distinctions: **repository kinds**, **components vs assets**, and
**cache semantics**.

## The three kinds

| Kind | What it is | Who writes | Typical use |
|---|---|---|---|
| **proxy** | a cache in front of an upstream URL | nobody (read-only to clients) | Maven Central, npmjs, PyPI, Docker Hub |
| **hosted** | a store you publish to | your CI / developers | your own artifacts, internal packages, built images |
| **group** | a virtual repo that aggregates others in priority order | nobody (read-only) | one URL for "resolve everything": `maven-public`, `npm-group` |

```
client ──▶ npm-group ──┬─▶ npm-hosted       (first: our private @platform packages)
                       └─▶ npm-proxy ──▶ registry.npmjs.org (cache miss only)
```

Two consequences people learn the hard way:

- **Group order is policy.** `npm-hosted` before `npm-proxy` means a private
  package wins over a public one with the same name (dependency confusion
  defence). Reverse it and an attacker's published `@platform/util` shadows yours.
- **A group cannot publish.** `npm publish` must target `npm-hosted` explicitly;
  the group is read-only by design.

## Components and assets

| Term | Meaning | Example (npm) | Example (docker) |
|---|---|---|---|
| **asset** | one file with checksums and headers | `lodash/-/lodash-4.17.21.tgz` | a layer blob `sha256:…` |
| **component** | a logical package/version grouping assets | `lodash:4.17.21` | `nginx:1.27` manifest |
| **repository** | the namespace those live in | `npm-proxy` | `docker-hosted` |
| **blob store** | the bytes, shared across repositories | — | — |

This is why "delete the artifact" is a two-step idea: deleting a component removes
the assets; **reclaiming the space is a separate task** (blob store compaction).

## Formats, in this platform

| Format | Repos | Why |
|---|---|---|
| **maven2** | `maven-central` (proxy), `maven-releases` / `maven-snapshots` (hosted), `maven-public` (group) | any JVM build; releases immutable, snapshots overwritable |
| **npm** | `npm-proxy`, `npm-hosted`, `npm-group` | front-end and Node tooling; private scoped packages |
| **pypi** | `pypi-proxy`, `pypi-hosted`, `pypi-group` | Python services and tooling |
| **docker** | `docker-hosted` (registry), `docker-proxy` (Docker Hub) | images built in CI, plus a pull-through cache |
| **raw** | `raw-uploads` | tarballs, binaries, test fixtures that are not a package format |
| apt/yum/helm | — | **Pro edition** in most versions; if you need them, verify in your build before designing around it |

Format support differs by edition and version. The five above are the ones this
design relies on.

## Cache semantics (the part that bites in production)

| Mechanism | Behaviour | Practical effect |
|---|---|---|
| **positive cache** | first request fetches from upstream and stores; later requests are served locally | the whole point: builds stop depending on the internet |
| **TTL** | after the TTL, Nexus revalidates with the upstream (`HEAD`/`If-Modified-Since`) | too short = chatty; too long = stale metadata (rarely a problem for releases) |
| **negative cache** | a 404 from upstream is remembered for a short period | stops hammering an upstream for a package that does not exist; must be cleared when you publish it upstream |
| **metadata staleness** | maven `maven-metadata.xml` and npm packument can lag | "the version exists upstream but not here" → run *Invalidate cache* per repo, not a full reindex |
| **not a mirror** | proxy stores only what was requested, not everything | a cold proxy is slow for the first build; warm it deliberately |
| **stale-while-offline** | with the upstream down, cached artifacts keep serving; new ones 502 | this is the behaviour you want: degraded, not dead |

Verify the difference, don't assume it:

```bash
# two requests: the second must NOT hit the internet
curl -sSI https://nexus.lab.internal:8443/repository/npm-proxy/lodash | grep -iE 'x-cache|age|via'
./scripts/nexus-verify-cache.sh --format npm --package lodash --version 4.17.21
```

## Immutability and checksums

| Concept | Reality |
|---|---|
| releases | a hosted release repository should be append-only: re-publishing `1.2.3` is how "same version, different bytes" incidents happen |
| SHA-256 | every asset stores checksums; CI should verify them, not blindly trust the download |
| signatures | Nexus can host `.asc` signatures; verifying them is your build's job |
| redeploy policy | set hosted repos to **disable redeploy** (or use staging + release workflow) so a version is written once |
| snapshots | deliberately mutable; that is what "snapshot" means — never deploy a snapshot to production |

## Routing rules and content selectors

| Feature | What it does | Use here |
|---|---|---|
| **routing rule** | decides, per path, whether a request goes to a group member, is blocked, or is served from another repo | block a known-vulnerable package range, or force `@platform/*` to `npm-hosted` |
| **content selector** | a path matcher used inside privileges | the only way to scope a deploy token to `com/acme/*` instead of a whole repo |

Content selectors are a **security** boundary (see `05-security.md`): a token with
`nx-repository-view-npm-*-add` on a selector-limited repo is the difference between
"CI can publish its package" and "CI can publish anything".

## What a repository manager is *not*

| Not | Why | Use instead |
|---|---|---|
| a build cache (compiled objects) | it stores artifacts, not task outputs | GitLab cache, `ccache`, remote build cache |
| an image scanner | Nexus has a health check, not a CVE feed (that is Nexus IQ / Pro) | Trivy in `ci-templates/templates/security-scan` |
| a universal filesystem | raw repo is a last resort, not a data lake | object storage (`object-storage/silo/`) |
| a backup target | no versioning/immutability semantics | PBS, silo, git |
| a package *decision* | a proxy will faithfully serve a malicious package | pinned versions + review + `npm audit` in CI |

## The mental model to carry into the rest of the docs

```
CI needs a dependency
  → asks the *group* URL for the format (one name, one credential)
      → group checks hosted first (ours), then proxy (theirs)
          → hit  → served from the blob store, no internet
          → miss → proxy fetches upstream, stores, serves
  → build output is *published* to the hosted repo, never to the group
```

Everything in `01`–`05` is a consequence of that flow: sizing (blob store, heap),
layout (which repos), CI (which URLs and credentials), operations (which tasks),
security (who may write where). 
