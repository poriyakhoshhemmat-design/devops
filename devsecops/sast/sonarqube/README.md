# sonarqube — the SAST that reads your code

SonarQube is the only tool in this section that analyses **the code you wrote**. Trivy
and Snyk tell you a dependency is vulnerable; SonarQube tells you *your* function
concatenates user input into a SQL string, that the new module has 12% duplication,
and that coverage on the changed file is 41%.

Two things it does that nothing else here does:

1. **Dataflow/taint analysis** — it follows untrusted input from a source to a sink.
2. **A quality gate on new code** — the only mechanism that stops a codebase from
   decaying while it is being fixed, because it never asks you to clean up history.

## Edition reality (read this before promising anything)

| Capability | Community | Developer | Enterprise |
|---|---|---|---|
| rules + quality gate on **main** branch | ✅ | ✅ | ✅ |
| **branch/PR analysis** | ❌ | ✅ | ✅ |
| PR decoration (comments in the MR) | ❌ | ✅ | ✅ |
| advanced taint analysis (injection depth) | limited | ✅ | ✅ |
| security hotspots | ✅ | ✅ | ✅ |
| monorepo/multi-project reports | ❌ | ✅ | ✅ |

The honest consequence: on Community, a merge request is analysed by scanning the
*whole main branch* with the MR's code checked out — you get findings, but no
line-level PR comments and no per-branch gate. If the budget is zero, run it as a
main-branch gate plus a nightly report, and let Trivy/Snyk do the per-MR blocking.
That is the configuration this directory assumes, with the Developer-edition upgrade
path documented rather than pretended.

## Architecture in one paragraph

`sonar-scanner` (a JVM CLI in CI) sends sources to the **web server**, which persists
the project/issue/measure data in **PostgreSQL** and computes analysis in an
**embedded Elasticsearch** index. The scanner does not decide pass/fail — the server
evaluates the **quality gate** and the CI polls for the verdict
(`sonar.qualitygate.wait=true`). Nothing is stored in git, and the Elasticsearch
index is a rebuildable cache: **back up the database, not the data directory.**

## Setup: local server + first project

```bash
cd sast/sonarqube
docker compose -f config/docker-compose.yml up -d          # sonarqube:10-community + postgres 16
curl -sf localhost:9000/api/system/status                   # STARTING -> UP takes ~60s
./scripts/setup-token.sh 2>/dev/null || true                # admin token, one time
export SONAR_HOST_URL=http://localhost:9000 SONAR_TOKEN=...
./config/gate-setup.sh                                      # create the "platform new code" gate
./scripts/sonar-scan.sh ../..                               # scan this monorepo
```

The compose file exists because a scanner without a server proves nothing — but the
*server* is not the deliverable. Treat it as a 4 GB RAM lab box; production is the
same three processes with TLS, an LDAP/SAML realm and a real Postgres.

## Quality gate: the only gate that works

`config/gate-setup.sh` creates a gate called **platform new code** with the conditions
that actually prevent decay:

| Metric | Operator | Threshold | Why |
|---|---|---|---|
| `new_coverage` | ≥ | 80% | new code is testable by definition |
| `new_duplicated_lines_density` | ≤ | 3% | copy-paste is where fixes get forgotten |
| `new_vulnerabilities` | = | 0 | blocking on new security issues |
| `new_security_hotspots_reviewed` | = | 100% | unreviewed hotspots are unknown risk |
| `new_blocker_violations` | = | 0 | crash-level bugs |
| `new_critical_violations` | = | 0 | |

Nothing about *overall* coverage — gating the whole project on day one is how a gate
gets bypassed. `sonar.qualitygate.wait=true` makes the CI job fail on the verdict, and
`scripts/quality-gate.sh` re-checks it from a release job for the same reason Trivy
keeps its JSON: the verdict must be retrievable after the job log is gone.

## Coverage: the part everyone fakes

SonarQube does not run your tests. It reads a report, so the report must exist:

| Language | Produce | Property |
|---|---|---|
| Python (pytest) | `coverage xml -o coverage.xml` | `sonar.python.coverage.reportPaths` |
| JavaScript (jest) | `--coverageReporters=lcov` → `coverage/lcov.info` | `sonar.javascript.lcov.reportPaths` |
| Go | `go test -coverprofile=coverage.out`, `go tool cover -func` | `sonar.go.coverage.reportPaths` |
| Java | jacoco `xml` report | `sonar.coverage.jacoco.xmlReportPaths` |

If the path is wrong the project reports **0% coverage and still passes**, because 0%
of *new* lines covered with no tests is not distinguishable from a missing report
unless you gate on it. `scripts/sonar-scan.sh` refuses to run with
`SKIP_COVERAGE=1` unless explicitly allowed, and warns when the report file is absent.

## Scan what matters

`config/sonar-project.properties` is deliberately narrow: sources in, generated and
vendored code out, tests excluded from duplication metrics.

```properties
sonar.sources=.
sonar.exclusions=**/node_modules/**,**/.terraform/**,**/reports/**,**/*.min.js
sonar.tests=.
sonar.test.inclusions=**/*_test.go,**/test_*.py,**/*.test.ts
sonar.cpd.exclusions=**/migrations/**
```

Excluding `reports/` matters: the scanner artefact directory from
[`../trivy`](../trivy) is JSON of every finding, and analysing it as source is noise.

## Suppressions: four mechanisms, in order of preference

| Situation | Mechanism | Expiry |
|---|---|---|
| false positive | mark *False positive* with a comment | reviewed monthly (no native expiry) |
| deliberate design | mark *Won't fix* for that rule in that file | reviewed monthly |
| generated file | `sonar.exclusions` | n/a (structural) |
| one line in one file | `// NOSONAR` comment with a reason | grep-able, reviewed monthly |

`NOSONAR` without a reason is a code smell in review. The useful pattern is
`// NOSONAR(sql-injection): parameterised below, the literal is a table name from an
allowlist`.

## Operations that bite

| Symptom | Cause | Fix |
|---|---|---|
| `max virtual memory areas vm.max_map_count [65530] is too low` | Elasticsearch needs 262144 | `sysctl -w vm.max_map_count=262144` on the host |
| container starts, dies in 30 s | ES cannot write to a bind mount owned by root | `sonarqube_data:/opt/sonarqube/data`, not NFS |
| upgrade succeeds, analysis fails | scanner/plugin incompatible with the new server | upgrade the scanner first, then the server; never skip the LTA version |
| gate always passes | `sonar.qualitygate.wait` not set, or the gate is not the default for the project | set the gate as default (`config/gate-setup.sh` does) |
| coverage 0% | report path wrong or tests not run before the scan | run tests first, verify the file exists |
| analysis takes 20 min | `sonar.sources` includes `node_modules` | exclusions, and `sonar.scm.disabled=false` for accurate blame |

## What has not been run here

The configs and scripts here are validated structurally (`shellcheck`, compose config,
properties parse). The compose stack was **not** started in this environment and no
SonarQube server was reachable, so no scan result is claimed. The script prints the
exact command it would run and exits 2 when `SONAR_TOKEN`/`SONAR_HOST_URL` are unset —
a missing server must not look like a clean project.
