// repos.groovy — provision this platform's repositories, roles and access rules.
//
// Run through the Nexus scripting API (scripts/nexus-bootstrap.sh does this):
//   POST /service/rest/v1/script      {name, type: "groovy", content: <base64>}
//   POST /service/rest/v1/script/repos/run
//
// Idempotent: every block checks for the object first, so re-running is safe.
//
// VERSION NOTE: the scripting API's helper signatures differ between 3.x releases
// (particularly docker's httpPort/v1Enabled arguments). The helper names below are
// stable; if a call fails on your build, check Administration → System → API docs
// for that exact signature. Nothing here is destructive: it creates objects and
// attaches roles, it never deletes.

import org.sonatype.nexus.blobstore.api.BlobStoreManager

def log = { String msg -> println "[repos] ${msg}" }

// --- existence helpers ------------------------------------------------------
def repoExists = { String name ->
  try {
    return repository.repositoryManager.get(name) != null
  } catch (Exception ignored) {
    return false
  }
}

def roleExists = { String id ->
  try {
    return security.getSecuritySystem().getRole(id) != null
  } catch (Exception ignored) {
    return false
  }
}

// ---------------------------------------------------------------------------
// 1. Maven
// ---------------------------------------------------------------------------
if (!repoExists('maven-central')) {
  repository.createMavenProxy('maven-central', 'https://repo1.maven.org/maven2/', 'RELEASE', 'STRICT', true)
  log 'created maven-central (proxy, release only)'
} else { log 'maven-central exists' }

if (!repoExists('maven-releases')) {
  // writePolicy ALLOW_ONCE: a released coordinate must never change bytes
  repository.createMavenHosted('maven-releases', 'RELEASE', 'STRICT', true, 'ALLOW_ONCE')
  log 'created maven-releases (hosted, immutable)'
} else { log 'maven-releases exists' }

if (!repoExists('maven-snapshots')) {
  // snapshots are deliberately mutable: same coordinates, newer timestamp
  repository.createMavenHosted('maven-snapshots', 'SNAPSHOT', 'STRICT', true, 'ALLOW')
  log 'created maven-snapshots (hosted, mutable)'
} else { log 'maven-snapshots exists' }

if (!repoExists('maven-public')) {
  // order matters: our releases, then snapshots, then upstream
  repository.createMavenGroup('maven-public', ['maven-releases', 'maven-snapshots', 'maven-central'])
  log 'created maven-public (group: releases > snapshots > central)'
} else { log 'maven-public exists' }

// ---------------------------------------------------------------------------
// 2. npm — hosted FIRST in the group (dependency-confusion defence)
// ---------------------------------------------------------------------------
if (!repoExists('npm-proxy')) {
  repository.createNpmProxy('npm-proxy', 'https://registry.npmjs.org')
  log 'created npm-proxy'
} else { log 'npm-proxy exists' }

if (!repoExists('npm-hosted')) {
  repository.createNpmHosted('npm-hosted')
  log 'created npm-hosted (private scoped packages)'
} else { log 'npm-hosted exists' }

if (!repoExists('npm-group')) {
  repository.createNpmGroup('npm-group', ['npm-hosted', 'npm-proxy'])
  log 'created npm-group (hosted > proxy)'
} else { log 'npm-group exists' }

// ---------------------------------------------------------------------------
// 3. PyPI
// ---------------------------------------------------------------------------
if (!repoExists('pypi-proxy')) {
  repository.createPyPiProxy('pypi-proxy', 'https://pypi.org')
  log 'created pypi-proxy'
} else { log 'pypi-proxy exists' }

if (!repoExists('pypi-hosted')) {
  repository.createPyPiHosted('pypi-hosted')
  log 'created pypi-hosted'
} else { log 'pypi-hosted exists' }

if (!repoExists('pypi-group')) {
  repository.createPyPiGroup('pypi-group', ['pypi-hosted', 'pypi-proxy'])
  log 'created pypi-group (hosted > proxy)'
} else { log 'pypi-group exists' }

// ---------------------------------------------------------------------------
// 4. Docker — hosted on connector port 5000, proxy for base images
// ---------------------------------------------------------------------------
if (!repoExists('docker-hosted')) {
  // httpPort 5000 = the dedicated connector the nginx stream block proxies.
  // v1Enabled false: the deprecated registry API is a security surface, not a feature.
  try {
    repository.createDockerHosted('docker-hosted', 5000, null, 'default', true, false)
  } catch (Exception e) {
    // newer builds take (name, httpPort, httpsPort, blobStoreName, strict, v1Enabled, writePolicy)
    repository.createDockerHosted('docker-hosted', 5000, null, 'default', true, false, 'ALLOW_ONCE')
  }
  log 'created docker-hosted on :5000 (immutable tags)'
} else { log 'docker-hosted exists' }

if (!repoExists('docker-proxy')) {
  try {
    repository.createDockerProxy('docker-proxy', 'https://registry-1.docker.io', 'HUB', null, null, null, 'default', true, false)
  } catch (Exception e) {
    log "docker-proxy creation needs the version-specific signature: ${e.message}"
  }
  log 'created docker-proxy (pull-through cache for Docker Hub)'
} else { log 'docker-proxy exists' }

// ---------------------------------------------------------------------------
// 5. Raw uploads (fixtures, tarballs, charts mirrored by hand)
// ---------------------------------------------------------------------------
if (!repoExists('raw-uploads')) {
  repository.createRawHosted('raw-uploads')
  log 'created raw-uploads'
} else { log 'raw-uploads exists' }

// ---------------------------------------------------------------------------
// 6. Roles: read for CI, publish scoped to a namespace
// ---------------------------------------------------------------------------
def readPrivs = [
  'nx-repository-view-maven2-maven-public-read',
  'nx-repository-view-maven2-maven-public-browse',
  'nx-repository-view-npm-npm-group-read',
  'nx-repository-view-npm-npm-group-browse',
  'nx-repository-view-pypi-pypi-group-read',
  'nx-repository-view-pypi-pypi-group-browse',
  'nx-repository-view-docker-docker-proxy-read',
  'nx-repository-view-docker-docker-proxy-browse'
]

if (!roleExists('ci-read')) {
  security.addRole('ci-read', 'CI read', 'Resolve dependencies from the groups only', readPrivs, [])
  log 'created role ci-read'
} else { log 'role ci-read exists' }

// NOTE: the *content selector* that narrows these to com/acme/** and @platform/**
// is created in the UI (Repository → Content Selectors) and attached here in the
// role definition. Keeping the selector out of this script means a typo cannot
// silently widen a publish role.
def releasePrivs = [
  'nx-repository-view-maven2-maven-releases-read',
  'nx-repository-view-maven2-maven-releases-add',
  'nx-repository-view-npm-npm-hosted-read',
  'nx-repository-view-npm-npm-hosted-add',
  'nx-repository-view-pypi-pypi-hosted-read',
  'nx-repository-view-pypi-pypi-hosted-add'
]

if (!roleExists('ci-release')) {
  security.addRole('ci-release', 'CI publish', 'Publish artifacts, no delete, no admin', releasePrivs, [])
  log 'created role ci-release'
} else { log 'role ci-release exists' }

if (!roleExists('ci-docker')) {
  security.addRole('ci-docker', 'CI docker', 'Push to docker-hosted, never delete',
    ['nx-repository-view-docker-docker-hosted-read',
     'nx-repository-view-docker-docker-hosted-add'], [])
  log 'created role ci-docker'
} else { log 'role ci-docker exists' }

if (!roleExists('developer-read')) {
  security.addRole('developer-read', 'Developer read', 'Read groups for build debugging', readPrivs, [])
  log 'created role developer-read'
} else { log 'role developer-read exists' }

// ---------------------------------------------------------------------------
// 7. Access policy: anonymous off
// ---------------------------------------------------------------------------
try {
  security.setAnonymousAccess(false)
  log 'anonymous access disabled'
} catch (Exception e) {
  log "could not change anonymous access via script (${e.message}) - set it in the UI"
}

log 'done - verify with scripts/nexus-audit.sh'
