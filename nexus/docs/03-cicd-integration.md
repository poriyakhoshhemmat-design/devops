# 03 — CI/CD integration: the URLs, the credentials, the snippets

The repository only earns its keep if no pipeline reaches the public internet. That
means every tool needs one config line pointing at Nexus, and one credential that
cannot do more than publish one namespace.

## Credentials model

| Identity | Privileges | Used by |
|---|---|---|
| `svc-ci-read` | `nx-repository-view-*-*-read` on the three groups | all build jobs (resolve dependencies) |
| `svc-ci-release` | `read` + `add` on `maven-releases`, `npm-hosted`, `pypi-hosted` scoped by content selector | release jobs only |
| `svc-ci-docker` | `nx-repository-view-docker-docker-hosted-*` | image build/push |
| `nx-anonymous` | **disabled** | — |
| admin | everything, UI only | humans, break-glass |

Deliver them as **GitLab CI variables** (protected + masked), never in a repo:

```yaml
variables:
  NEXUS_URL: "https://nexus.lab.internal:8443"
  NEXUS_PULL_USER: "$NEXUS_CI_READ_USER"
  NEXUS_PULL_TOKEN: "$NEXUS_CI_READ_TOKEN"
```

| Rule | Why |
|---|---|
| separate read and release identities | a compromised build job must not be able to publish a "release" |
| content selector on the release role | `com/acme/*` only: the token cannot publish into someone else's namespace |
| tokens, not passwords | revocable and rotatable without touching a person's account |
| protected variables | a feature-branch pipeline should not hold release rights |

## npm

```ini
# .npmrc (committed; no secrets in it)
registry=https://nexus.lab.internal:8443/repository/npm-group/
//nexus.lab.internal:8443/repository/npm-group/:_authToken=${NEXUS_PULL_TOKEN}
//nexus.lab.internal:8443/repository/npm-proxy/:_authToken=${NEXUS_PULL_TOKEN}
//nexus.lab.internal:8443/repository/npm-hosted/:_authToken=${NEXUS_RELEASE_TOKEN}
always-auth=true
strict-ssl=true
```

```bash
# the one line people forget: the group resolves, the hosted repo publishes
npm ci --registry https://nexus.lab.internal:8443/repository/npm-group/
npm publish --registry https://nexus.lab.internal:8443/repository/npm-hosted/
```

| Detail | Why |
|---|---|
| publish to `npm-hosted`, never the group | a group is read-only by design |
| `@platform` scope in `package.json` | makes the private package explicit and routable |
| `npm ci` (not `npm install`) | fails on a lockfile mismatch instead of silently resolving something new |
| `strict-ssl=true` | a proxy with `strict-ssl=false` invites MITM on dependencies |

## Python (pip / uv / poetry)

```ini
# pip.conf  (or PIP_CONFIG_FILE pointing at it)
[global]
index-url = https://nexus.lab.internal:8443/repository/pypi-group/simple
extra-index-url = https://nexus.lab.internal:8443/repository/pypi-hosted/simple
trusted-host = nexus.lab.internal
```

```bash
# credentials via environment, not the file
export PIP_INDEX_URL="https://${NEXUS_PULL_USER}:${NEXUS_PULL_TOKEN}@nexus.lab.internal:8443/repository/pypi-group/simple"
pip install -r requirements.txt --no-input

# publishing (twine, or uv publish)
twine upload --repository-url https://nexus.lab.internal:8443/repository/pypi-hosted/ dist/*
```

`uv` and `poetry` read the same index URL through their own config
(`UV_INDEX_URL`, `[[tool.poetry.source]]`), so the Nexus name is the only thing they
need to share.

## Java (Maven / Gradle)

```xml
<!-- ~/.m2/settings.xml -->
<settings>
  <mirrors>
    <mirror>
      <id>nexus</id>
      <!-- everything, including plugins: a build that resolves plugins from the
           internet is a build that fails when the internet does -->
      <mirrorOf>*</mirrorOf>
      <url>https://nexus.lab.internal:8443/repository/maven-public/</url>
    </mirror>
  </mirrors>
  <servers>
    <server>
      <id>nexus-releases</id>
      <username>${env.NEXUS_RELEASE_USER}</username>
      <password>${env.NEXUS_RELEASE_TOKEN}</password>
    </server>
  </servers>
</settings>
```

```groovy
// build.gradle.kts (excerpt)
repositories {
    maven { url = uri("https://nexus.lab.internal:8443/repository/maven-public/") }
}
publishing {
    repositories {
        maven {
            name = "nexus"
            url = uri("https://nexus.lab.internal:8443/repository/maven-releases/")
            credentials { username = System.getenv("NEXUS_RELEASE_USER"); password = System.getenv("NEXUS_RELEASE_TOKEN") }
        }
    }
}
```

`<mirrorOf>*</mirrorOf>` is deliberate: a partial mirror (only `central`) leaves
plugin and transitive resolution going to the internet, which is the half of the
build nobody watches.

## Docker

```bash
# login once per job (token, not password)
echo "$NEXUS_DOCKER_TOKEN" | docker login nexus.lab.internal:5000 -u "$NEXUS_DOCKER_USER" --password-stdin

# build, tag, push to the hosted registry
docker build -t nexus.lab.internal:5000/docker-hosted/api:$CI_COMMIT_SHORT_SHA .
docker push nexus.lab.internal:5000/docker-hosted/api:$CI_COMMIT_SHORT_SHA

# pull through the proxy for base images (avoids Docker Hub rate limits)
docker pull nexus.lab.internal:5000/docker-proxy/library/nginx:1.27
docker tag  nexus.lab.internal:5000/docker-proxy/library/nginx:1.27 \
            nexus.lab.internal:5000/docker-hosted/base/nginx:1.27
```

| Rule | Why |
|---|---|
| always `--password-stdin` | `-p` lands in the job log and in `ps` |
| tag by commit SHA, add `:latest` only on the default branch | reproducible deploys (see `ci-templates/templates/docker-build`) |
| base images go through `docker-proxy` | one cache, no Hub rate limit, same bytes for every runner |
| `docker-hosted` is append-only per tag | overwriting a tag is how a rollback deploys nothing |

## Wiring it into this monorepo's components

`ci-templates/templates/docker-build/template.yml` builds and pushes; point its
`image_name` at the Nexus registry:

```yaml
include:
  - component: $CI_SERVER_FQDN/poriyakhoshhemmat-design/ci-templates/docker-build@1.0.0
    inputs:
      image_name: "nexus.lab.internal:5000/docker-hosted/api"
      tag_latest: true
```

For npm/pip/Java projects, the useful addition is a **dependency-warm job** that
runs before the build stage and fills the cache once per lockfile hash:

```yaml
warm-cache:
  stage: .pre
  image: node:22-alpine
  rules:
    - changes: ["package-lock.json"]
  script:
    - npm ci --registry "$NEXUS_URL/repository/npm-group/" --prefer-offline
  cache:
    key:
      files: [package-lock.json]
    paths: [node_modules/]
```

A cold proxy makes the first pipeline after a repository purge slow; a warm one
makes every later pipeline fast, and the warm job is the only place you pay for it.

## Proving the cache is real

```bash
./scripts/nexus-verify-cache.sh --format npm --package lodash --version 4.17.21
./scripts/nexus-verify-cache.sh --format pypi --package requests --version 2.32.3
```

It requests the artifact **twice** and fails if the second request is not served
locally (checksum + timing + `X-Cache`-style headers where the format exposes
them). "The build is green" does not prove the proxy is caching; this does.

## When Nexus is down

| Phase | Behaviour | CI policy |
|---|---|---|
| resolve (npm/pip/maven) | 503 from the group | **fail the build**: do not fall back to the internet, or you lose the guarantee |
| docker pull | 503 | fail, unless the image is already on the runner |
| publish | 503 | retry twice, then fail the release job (a partial release is worse) |
| long outage | CI blocked | a documented, temporary override with `--registry https://registry.npmjs.org`, logged as an incident, reverted after |

The last row is the only acceptable fallback: an *explicit*, time-boxed decision by
a human, not a silent default in a pipeline.
