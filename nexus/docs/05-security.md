# 05 — Security: who can read, who can publish, and what can poison a build

An artifact repository is a supply-chain chokepoint. It is also, by design, a place
where "read everything" is normal — which makes the rules below different from a
typical web app.

## Identity: realms

| Realm | What it authenticates | Use here |
|---|---|---|
| **Local** | users created inside Nexus | service accounts (`svc-ci-*`), break-glass admin |
| **LDAP / Active Directory** | your directory | humans; offboarding in one place |
| **SAML / OIDC** | an IdP (Pro in older versions; verify in yours) | the correct long-term answer for humans |
| **Docker Bearer Token** | registry clients | enabled automatically for docker repos |
| **npm / PyPI realms** | form-login flows for those formats | used by `npm login` / `twine` |
| **RUT Auth** | token in the URL | legacy; avoid |

Humans in the directory, services in Local. A human account with a local password is
a credential nobody rotates.

## Privileges and roles

Nexus privileges are fine-grained and format-specific:

| Privilege family | Examples | Grants |
|---|---|---|
| `nx-repository-view-<format>-<repo>-*` | `nx-repository-view-npm-npm-proxy-read` | read/browse on one repository |
| `nx-repository-view-*-add` | `…-npm-hosted-add` | publish |
| `nx-repository-view-*-edit` | `…-delete` | delete assets (dangerous) |
| `nx-component-upload` | per format | upload a component without full edit |
| `nx-repository-admin-*` | — | change repository configuration |
| `nx-apikey-all`, `nx-tasks-all` | — | tokens/tasks: effectively admin |

| Role | Composition | Who |
|---|---|---|
| `ci-read` | `read` + `browse` on the three groups | every build job |
| `ci-release-npm` | `read` + `add` on `npm-hosted` (selector: `@platform/**`) | npm release job |
| `ci-release-maven` | `read` + `add` on `maven-releases` (selector: `com/acme/**`) | maven release job |
| `ci-docker` | `read` + `add` on `docker-hosted` | image build job |
| `developer-read` | group read | humans debugging a build |
| `nexus-admin` | `nx-all` | two named humans, with 2FA in the IdP |

The reusable idea: **content selectors make a role narrower than a repository.**
`add` on `npm-hosted` is a licence to publish `lodash`; `add` on `npm-hosted`
*within selector `@platform/**`* is a licence to publish your own packages.

## Anonymous access: off, with one deliberate exception

```bash
# verify (this must report that anonymous is disabled)
curl -s -u admin:… "$NEXUS_URL/service/rest/v1/security/anonymous" | jq
```

| Setting | Value | Why |
|---|---|---|
| anonymous disabled | global | an open proxy lets anyone use your bandwidth and map your dependency graph |
| one anonymous raw repo (optional) | `raw-public` | only if something genuinely needs unauthenticated fetch; never a proxy |

If a tool cannot authenticate, fix the tool or the CI variable — do not re-enable
anonymous access "for a minute". It stays on for years.

## TLS and the docker bearer flow

| Control | Value |
|---|---|
| public entrypoint | nginx with TLS 1.2+, HSTS; Nexus itself only on 127.0.0.1 |
| `X-Forwarded-Proto` / `X-Forwarded-Port` | set, or docker/npm clients build wrong URLs in redirects |
| docker connector | never exposed raw; port 5000 through a TCP proxy, and only from CI/office VLANs |
| certificate names | `nexus.lab.internal` consistent between proxy and Nexus (`NX_OPTS` `-Dnexus-…` base URL if needed) |
| metrics token | separate credential; metrics are not public |

The classic broken-docker-proxy symptom — `v2 ping` succeeds but `pull` returns 401
from a URL on the wrong port — is almost always a missing `X-Forwarded-Port`.

## Supply-chain risks this layer can and cannot stop

| Risk | Nexus helps | Nexus does not help |
|---|---|---|
| dependency confusion (a public package shadows your private name) | **yes**: hosted listed first in the group, scoped names, routing rules | a developer adding the public registry to `.npmrc` on their laptop |
| typosquatting | partially: one reviewed proxy path, immutable hosted versions | a developer typing the wrong name and pinning it |
| malicious package update (same name, new version) | yes if you pin + lockfiles + cleanup policy that keeps the pinned version | an auto-updating dependency range (`^1.x`) |
| cache poisoning / tampered upstream | checksums stored per asset; TLS to upstreams | an upstream that signs nothing |
| leaked deploy token | scoped roles + content selectors | a token with `nx-all` |
| CVE in a published artifact | not really — that is a scanner's job | `ci-templates/templates/security-scan` (Trivy), SBOM generation |

The honest division: **Nexus controls provenance and access; a scanner controls
vulnerability; a lockfile controls reproducibility.** Do all three, and do not
pretend one substitutes for another.

## Repository health check vs a real scanner

Nexus's repository health check HEAD-requests files in proxy repos and reports
missing/corrupt artifacts. Useful for "is the cache coherent?", useless for "is this
package vulnerable". Keep the health check on a weekly task and let Trivy fail the
pipeline on `HIGH`/`CRITICAL` — that is what `ci-templates/templates/security-scan`
already does.

## Audit and rotation

| What | Where |
|---|---|
| who uploaded/deleted what | Nexus audit log (UI) → ship to your log store; the request log has the raw trail |
| privilege changes | same audit stream — alert on `nx-all` grants |
| deploy token use | request log; a token used from an unexpected IP is the signal |
| rotation | `svc-ci-*` tokens quarterly; on offboarding, revoke in Nexus **and** remove the CI variables |

## Hardening checklist

- [ ] anonymous access disabled globally; verified with the API, not the UI only
- [ ] admin password changed from `admin.password`, stored offline, used only for provisioning
- [ ] humans authenticate via LDAP/OIDC; local accounts are services only
- [ ] `ci-read` can only read; `ci-release-*` scoped by content selector
- [ ] no token with `nx-all` outside break-glass, and 2FA on the humans who hold it
- [ ] docker connector reachable only from CI/office VLANs, never from the internet
- [ ] public entrypoint is nginx with TLS 1.2+, HSTS, and `X-Forwarded-*` set
- [ ] upstream URLs are HTTPS (`http` proxy to an upstream is a MITM waiting to happen)
- [ ] cleanup policies keep pinned/released artifacts; hosted repos are append-only
- [ ] audit stream shipped off-box; alert on privilege escalation
- [ ] `scripts/nexus-audit.sh` in cron: anonymous, task failures, disk headroom
