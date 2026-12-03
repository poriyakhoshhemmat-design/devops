# owasp-zap — the dynamic scanner

ZAP (Zed Attack Proxy) is the DAST tool in this repository. It is passive by default
and active on request: the passive scanner reads every response for missing headers,
cookie flags, exposed comments and error leakage; the active scanner *sends payloads*
at every parameter it can reach.

| Mode | What it does | Time | Gate |
|---|---|---|---|
| **baseline** | spider + passive scan + a handful of safe active rules | ~2-5 min | block on High |
| **full** | spider + Ajax spider + all active rules | 30-60 min | nightly, ticket |
| **api** | imports an OpenAPI/SOAP spec, attacks every declared endpoint | 5-20 min | block on High |
| **authenticated full** | the above, logged in, two accounts | 45-90 min | manual + report |

The single most common mistake is running "baseline" against a login page and
concluding the app is clean. Every plan here either authenticates or states in its
report that it did not.

## Rules: the difference between a gate and a toy

ZAP reports *alerts*, not findings. A default scan of a normal app produces dozens of
alerts that are correct-but-irrelevant (a missing `X-Permitted-Cross-Domain-Policies`
header) and a few that are critical. `config/zap-rules.tsv` is the tuning:

```
10038  FAIL   # Content Security Policy Header Not Set   -> gate it
10021  IGNORE # X-Content-Type-Options                  -> handled by the ingress
10098  FAIL   # Cross-Domain Misconfiguration
40012  FAIL   # Cross Site Scripting (Reflected)
```

Three actions only:

| Action | Meaning |
|---|---|
| `FAIL` | exit code 2 — blocks the pipeline |
| `WARN` | exit code 1 — visible, does not block (`-I` makes even this pass) |
| `IGNORE` | not reported at all |

The rule ids are stable across versions; the descriptions in the file are comments so
the next person does not have to look up `10038`.

## Authentication: the only way a scan means anything

`config/zap-automation.yaml` is the full plan (automation framework), with a `context`
that logs in and a **verification URL** that proves the session is real:

```yaml
authentication:
  method: json                    # POST /api/login with a JSON body
  parameters:
    loginUrl: https://staging.example.com/api/login
    loginRequestData: '{"user":"scan","pass":"${SCAN_PASSWORD}"}'
  verification:
    method: response
    pollEachResponse: false
```

If verification fails, ZAP aborts — which is the point. A scan that quietly stays
logged out produces a report full of login-page findings and a false sense of
coverage.

Two accounts (`scan-a`, `scan-b`) exist for IDOR checks: swap an object id from one
session and see whether the other can read it. That is a manual or scripted test;
ZAP's active scanner does not do authorisation logic for you.

## Running

```bash
# passive, against a stack you own
./scripts/zap-scan.sh --mode baseline --target http://localhost:8080 --scope ../scope/local.yaml

# API scan driven by the service's OpenAPI document
./scripts/zap-scan.sh --mode api --target http://localhost:8080 --spec ./openapi.json --scope ../scope/local.yaml

# full active scan (needs active_scanning: true in the scope file)
./scripts/zap-scan.sh --mode full --target https://staging.example.com --scope ../scope/staging.yaml

# authenticated plan (the automation framework)
./scripts/zap-scan.sh --mode plan --target https://staging.example.com --scope ../scope/staging.yaml
```

Runner selection: the container `ghcr.io/zaproxy/zap-stable` if Docker is available,
otherwise a local `zap.sh`. Both are the same ZAP, and the script says which one it
used so a result can be reproduced.

## Exit codes and what they mean

| Exit | Meaning | Action |
|---|---|---|
| 0 | no FAIL alerts | pass |
| 1 | WARN alerts only | pass with `-I`, or fix them |
| 2 | FAIL alerts | block; the report names URLs and request ids |
| 3 | scan error (target unreachable, auth failed) | **investigate — never treat as pass** |

Exit 3 is why the script does not use `|| true`: an unreachable target must not look
like a clean application.

## The passive-scan trap

A passive scan cannot find SQL injection — it never sends a payload. It *can* find:
missing headers, insecure cookies, CORS misconfiguration, directory listing, stack
traces, exposed `.git`/`.env`, and version disclosure. That is worth gating, but it
is not "we tested for SQLi". The README of every DAST tool should carry that sentence;
most do not.

Active scanning has its own trap: it fuzzes *parameters it discovered*. A form behind
a multi-step flow, an endpoint that needs a valid JWT claim, a GraphQL field — none
are reachable by a spider. Depth requires an API spec or a recorded session, which is
why `--mode api` exists and why the OpenAPI document is treated as a testing input,
not documentation.

## WAF and CDN interference

| Symptom | Cause | Handling |
|---|---|---|
| every request 403 after ~50 requests | the WAF blocked the scanner | allowlist the scanner IP in staging, never in production |
| scan finds nothing at all | the WAF returns a generic block page, so there is nothing to analyse | same |
| scan finds "SQL injection" that a browser cannot reproduce | the WAF responded differently to the payload | reproduce manually before filing |
| injected `X-Forwarded-For` appears in findings | the scanner spoofs it; the app trusts it | a real finding, but classify as "trusts client headers" |

The honest position: DAST through a WAF tests the WAF's rules as much as the app. For
a real assessment, scan the origin directly from inside the network.

## Operations

| Task | Command |
|---|---|
| update ZAP | pin the image tag; upgrade deliberately, rule ids and defaults move |
| keep history | reports are dated JSON + HTML artefacts, one directory per run |
| re-scan after a fix | same URL, same rules file — the diff is the proof |
| triage | request/response pair from the JSON report, attached to the ticket |
| scheduled | nightly full scan against staging inside the maintenance window |

## What has not been run here

Plans and configs are validated as YAML/TSV and the script passes `shellcheck`; the
automation plan's job types and parameter names are checked against ZAP 2.15's
documented schema. **No scan was executed here** — no authorised target is reachable
from this environment. The script exits 2 without `--target`/`--scope`, and 3 if the
target cannot be reached, so a missing environment cannot masquerade as a pass.
