# Runbook — upstream outage (or Nexus itself is down)

**Scope:** a public registry is unavailable (npmjs, PyPI, Maven Central, Docker Hub),
**or** Nexus is unavailable. The first is degraded-but-fine; the second blocks every
build, and the two must not be handled the same way.

## A. An upstream registry is down

```bash
# is it the upstream or our proxy?
curl -sI --max-time 10 https://registry.npmjs.org/lodash | head -3
curl -sI --max-time 10 "$NEXUS_URL/repository/npm-proxy/lodash" | head -3
```

| Result | Meaning | Action |
|---|---|---|
| upstream down, Nexus returns 200 for cached packages | working as designed | nothing; builds with warm caches stay green |
| upstream down, Nexus returns 502 for a **new** package | cache miss | wait, or vendor the dependency temporarily |
| upstream up, Nexus 502 | our proxy/egress/TLS | step A2 |
| both 502 | DNS at Nexus, or egress blocked | step A2 |

### A2. Nexus cannot reach the upstream

```bash
# from the Nexus host
curl -sI --max-time 10 https://registry.npmjs.org/lodash | head -3
curl -v --max-time 10 https://registry-1.docker.io/v2/ 2>&1 | grep -E 'HTTP|error'
journalctl -u nexus -n 100 | grep -iE 'proxy|connect|SSL|timed out'
```

| Finding | Fix |
|---|---|
| DNS failure | fix resolvers on the host (`resolvectl status`), then *Invalidate cache* for the repo |
| TLS failure (expired CA store) | update `ca-certificates`, restart Nexus |
| egress firewall change | re-allow the four upstreams: `repo1.maven.org`, `registry.npmjs.org`, `pypi.org`, `registry-1.docker.io` |
| slow, not failing | raise `NEXUS_PROXY_CONNECT_TIMEOUT`/`READ_TIMEOUT`; do not disable TLS to "make it work" |

### A3. What CI should do during an upstream outage

| Build needs | Behaviour |
|---|---|
| only cached dependencies (normal case) | **keep building**; this is the entire point of the proxy |
| a brand-new dependency | fail with a clear message, not a mysterious 502 |
| docker base image not yet cached | fail; do not push a `latest` built from something random |

The only acceptable bypass is a human, time-boxed decision (change the registry URL
in one job, log an incident, revert). A pipeline that silently falls back to the
internet removes the guarantee the repository exists to provide.

## B. Nexus itself is down

This blocks every build. Treat it as a service outage, not a cache problem.

```bash
systemctl status nexus
journalctl -u nexus -n 200 --no-pager
df -h /var/lib/nexus
curl -sf http://127.0.0.1:8081/service/rest/v1/status && echo up || echo down
```

| Finding | Action |
|---|---|
| process running, API 503 | look for DB lock/compaction; do not kill -9, stop cleanly |
| process gone, OOM in log | raise heap/direct memory, then start |
| disk full | `runbooks/blobstore-full.md` first: the DB may be damaged |
| DB corruption after unclean stop | restore the latest export + blobs (`runbooks/restore.md`) — do not hand-edit the DB |

### B2. Interim options while Nexus is restored

| Option | Risk |
|---|---|
| point CI at upstreams directly, temporarily | loses reproducibility and the audit trail; must be reverted |
| use a runner's local cache | works for repeated builds of the same lockfile; hides broken pipes |
| restore an older backup | loses recently cached artifacts (fine) and recently published ones (check!) |

Publish is the one thing you must not lose silently: if a release job pushed
artifacts after the last backup, restoring older state makes a deployed version
nonexistent. Check `GET /service/rest/v1/components` before and after restore.

## C. Recovery checklist

```bash
curl -sf "$NEXUS_URL/service/rest/v1/status" >/dev/null && echo "api ok"
./scripts/nexus-audit.sh
./scripts/nexus-verify-cache.sh --format npm --package lodash --version 4.17.21
# warm the cache deliberately rather than discovering cold spots in a release
#   (a CI job with `npm ci` + `pip install -r` against the groups is enough)
```

## D. Record

- Which upstream, for how long, and how many builds were impacted.
- Whether any build bypassed the proxy — and that the bypass was reverted.
- If Nexus was restored from backup: the delta of published artifacts, named.
- One concrete improvement: a cache-warm job, a longer TTL, or an alert that would
  have caught it earlier.
