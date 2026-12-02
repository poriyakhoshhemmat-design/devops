# Authorized testing: scope, rules of engagement, cleanup

Every active DAST scan is an attack on a system. This document is the gate between
"we have a scanner" and "we sent SQL injection payloads at something".

## 1. Scope file — the script refuses to run without one

Each target environment gets a scope file. The scan script reads it and refuses any
target not listed. A scope file is small on purpose:

```yaml
# scope/staging.yaml
environment: staging
owner: platform
authorized_by: poriya                      # a person, not a team
authorized_until: 2027-03-31               # scans stop working after this date
targets:
  - https://staging.example.com
  - https://staging.example.com/api
active_scanning: true                      # staging is ours and disposable
rate_limit_rps: 5                          # requests per second, hard cap
exclude_paths:
  - /api/billing/.*                        # third-party payment sandbox (see below)
  - /api/webhooks/test                     # fires real emails
  - /healthz
maintenance_window: "02:00-05:00 Asia/Tehran"
emergency_contact: platform@example.com
```

| Field | Why it is not optional |
|---|---|
| `authorized_by` | a name, so "who approved this" is answerable six months later |
| `authorized_until` | authorisation for a pentest is time-boxed; so is this |
| `active_scanning` | separates "look at headers" from "send exploit payloads" |
| `rate_limit_rps` | an unthrottled active scan is a denial-of-service test you did not schedule |
| `exclude_paths` | the single most common way a scan breaks something real |
| `maintenance_window` | active scans against shared staging during demo hours ends the programme |

## 2. What is never scanned, even with permission

| Target | Why |
|---|---|
| third-party payment/identity sandboxes | you do not own the infrastructure behind the API; their terms forbid it |
| production with `active_scanning: true` | an active scan writes data, triggers emails, and can corrupt state |
| a shared database behind the target | the scan does not know which rows it can destroy |
| anything reached through a CDN/WAF you do not control | you are attacking the CDN, and the findings are about the CDN |
| a target with real customer data | a found SQLi means the data was already exposed; that is an incident, not a scan |

The staging stack for this repo is disposable and seeded with synthetic data — that is
what makes `active_scanning: true` acceptable there.

## 3. Rate limits and load

| Setting | Value | Reasoning |
|---|---|---|
| `rate_limit_rps` | 5 | enough to find bugs, low enough that monitoring does not page |
| ZAP `-T` (minutes per rule) | 5 | bounds a single rule that hangs on a slow endpoint |
| ZAP `-m` (total minutes) | 45 | bounds the whole scan |
| concurrency | 1 host at a time | parallel hosts turn a scan into a load test |
| retries | none | a 500 caused by the scan is a finding, not a flake |

If the target's monitoring fires during a scan, the scan is misconfigured — not the
monitoring.

## 4. Authentication

Most of an application is behind a login. Two rules:

1. **Use a dedicated scan account**, never a real user's credentials, with the
   smallest role that reaches the feature (and a second account for IDOR checks).
2. **The scan account's data must be synthetic.** If the scanner finds an IDOR, it
   will read other accounts' data — that is the finding, and it must not be a
   customer's.

ZAP authentication is configured in `contexts` (form/json/script/header); see
`../owasp-zap/config/zap-automation.yaml`. A scan that only hits the login page
reports "0 findings" and means nothing — the plan verifies the session with a
`verification` URL that requires auth.

## 5. Destructive endpoints

An active scan will POST to every form and parameter it finds. Blacklist what is
destructive, in the scope file, before the first run:

| Pattern | Why |
|---|---|
| `/api/billing/*`, `*/payments/*` | creates charges |
| `*/webhooks/*`, `*/notify/*`, `*/invite/*` | sends real email/SMS |
| `DELETE` on anything owned by a real user | deletes real data |
| `/api/admin/*` with the scan account | often bypasses the kill-switch |
| file upload endpoints | can fill a disk |

## 6. Handling results

| Rule | Detail |
|---|---|
| findings are incidents until disproven | a found SQLi means data was exposed during the scan |
| no raw request/response in a public ticket | they contain tokens and PII; attach the ZAP report, restricted |
| fix, then re-scan the same URL | the proof is a second scan that no longer finds it |
| the report is an artefact, not an email | JSON in CI, HTML for humans, both dated |

## 7. Stop conditions

Abort the scan immediately if:

- the target starts returning 5xx for the *unauthenticated* baseline path,
- latency triples compared to the pre-scan baseline,
- the emergency contact says stop,
- the scan account gets locked out (usually a sign the target has rate limiting,
  which the scan should have respected).

`../owasp-zap/scripts/zap-scan.sh` will not retry after a 5xx burst during the passive phase: that
pattern is a target under stress, not an unstable scan.

## 8. After the programme

Sign-off requires: the report artefact, the fixed findings re-scanned, the accepted
findings with reasons and an expiry, and the scope file archived with its date. A
pentest whose scope file cannot be produced later is indistinguishable from an attack
that happened to have permission.
