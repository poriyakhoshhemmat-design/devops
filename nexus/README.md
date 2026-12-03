# nexus — the artifact layer

Every build in this platform needs three things that must not come from the
internet at build time: a package proxy (so CI survives an upstream outage and a
red CI does not mean "npm registry was slow"), a place to publish *our* artifacts,
and one URL that serves both.

That is Nexus Repository. It sits between the CI runners and the world:

```
   GitLab runners                    nexus.lab.internal:8443              upstreams
   ┌───────────────┐   npm / pip / maven / docker   ┌───────────────┐    ┌────────────┐
   │ ci-templates  │ ─────────────────────────────▶ │ maven-public  │───▶│ Maven Central│
   │ kubernetes  │      (pull-through cache)      │ npm-group     │───▶│ npmjs       │
   │ databases     │                                │ pypi-group    │───▶│ PyPI        │
   └───────────────┘ ◀── publish own packages ───── │ docker-hosted │    │ Docker Hub  │
                                                    │ raw-uploads   │    └────────────┘
                                                    └───────┬───────┘
                                              blob store: local disk + S3 (silo)
```

**Version assumption, stated up front:** Nexus Repository **3.x** (Java 17), the
community edition. Where an edition matters — HA, some formats, some policy
features — it is called out in the text rather than assumed. The formats this design
uses (maven2, npm, pypi, docker, raw) are available in OSS.

## Why a repository manager at all

| Problem without it | What Nexus does |
|---|---|
| CI breaks when npmjs/Maven Central has an outage | proxy repos serve the cached artifact; builds stay reproducible |
| every job re-downloads 800 MB of dependencies | one shared cache for all runners, on the LAN |
| "works on my machine" because a package version silently disappeared | hosted repos hold *your* released artifacts, immutable |
| no record of what was deployed | one URL per artifact, with checksums and timestamps |
| a compromised package lands in a dependency | proxy + policy + review point, not "whatever the internet served" |
| Docker pulls through Docker Hub rate limits | docker proxy repo with your own pull path |
| air-gapped or egress-restricted networks | proxy and hosted work identically; one allow-list entry |

## The model in one paragraph

A **repository** is a named store of one **format**. It is either a **proxy**
(caches an upstream), **hosted** (you publish to it), or a **group** (a single URL
that aggregates several repositories with priority order). Every artifact is stored
in a **blob store** shared by repositories, and addressed as a **component** (a
logical package/version) made of **assets** (the actual files). Permissions are
**privileges** grouped into **roles**, bound to **users** or **tokens**.

That paragraph is the whole product. `docs/00-concepts.md` expands it.

## What is inside

| Document | Scope |
|---|---|
| [`docs/00-concepts.md`](docs/00-concepts.md) | repository manager vs registry vs package index; proxy/hosted/group; components and assets; caching semantics (TTL, negative cache, stale-while-revalidate); checksums and immutability |
| [`docs/01-architecture.md`](docs/01-architecture.md) | the process, JVM and heap sizing, blob stores (file + S3), embedded DB and what that means for backup, tasks, REST/scripting API, HA reality, upgrade path |
| [`docs/02-repository-layout.md`](docs/02-repository-layout.md) | the exact repo list for this platform, routing rules, content selectors, cleanup policies, disk math, naming/URLs, and why docker is on its own port |
| [`docs/03-cicd-integration.md`](docs/03-cicd-integration.md) | GitLab CI wiring: `.npmrc`, `pip.conf`, `settings.xml`, docker login/pull/push, publish jobs, cache warming, and how the `ci-templates/` components point at it |
| [`docs/04-operations.md`](docs/04-operations.md) | tasks (cleanup, compaction, rebuild), backup and restore drill, monitoring/alerts, capacity, upgrade, and the "upstream is down" playbook |
| [`docs/05-security.md`](docs/05-security.md) | realms (Local, LDAP/AD, OIDC in Pro), roles/privileges, anonymous off, deployment tokens, TLS, content selectors as a security boundary, repository health check, supply-chain limits |
| [`runbooks/`](runbooks) | blob store full, upstream outage, restore, upgrade |
| `config/` | systemd unit, env template, nginx TLS/`docker-v2` proxy, and `repos.groovy` — the provisioning script that creates all of it idempotently |
| `scripts/` | `nexus-bootstrap.sh` (runs the Groovy via the REST API, dry-run by default), `nexus-audit.sh` (health, blob usage, anonymous access, stale tasks), `nexus-verify-cache.sh` (proves a proxy actually cached an artifact) |

## Quick start

```bash
# 1. install: systemd + env (heap and blob path are the two decisions that matter)
sudo install -m 600 config/nexus.env.example /etc/nexus/nexus.env
sudo install -m 644 config/nexus.service /etc/systemd/system/nexus.service
sudo systemctl daemon-reload && sudo systemctl enable --now nexus
sudo cat /var/lib/nexus/admin.password      # first-boot password, change it immediately

# 2. provision repositories, roles, cleanup policies (idempotent, dry-run by default)
./scripts/nexus-bootstrap.sh --dry-run
./scripts/nexus-bootstrap.sh --apply

# 3. prove the cache is real, not a 302 to the internet
./scripts/nexus-verify-cache.sh --format npm --package lodash --version 4.17.21
./scripts/nexus-audit.sh
```

## The three rules this design follows

1. **Nothing in CI reaches the public internet directly.** Runners get one
   allow-list entry (`nexus.lab.internal`) and every dependency comes through a
   proxy repo. A red build then means *our* code broke, not the internet.
2. **Released artifacts are immutable.** `maven-releases`, `npm-hosted` and
   `docker-hosted` are publish-once; a version that exists never changes, which is
   what makes a deploy reproducible six months later.
3. **Cache is disposable, hosted is not.** The blob store can be rebuilt from
   upstreams for proxies; hosted content and the database are the part that needs a
   backup and a restore drill.

## What has not been run here

`shellcheck` + `bash -n` on the scripts, and the Groovy provisioning script is
reviewed but **not executed** here (no Nexus instance in the authoring
environment). `nexus-bootstrap.sh --dry-run` prints every repository, role and
policy it would create without touching the server. `nexus-audit.sh` degrades to
SKIP without credentials — it is safe to run anywhere.
