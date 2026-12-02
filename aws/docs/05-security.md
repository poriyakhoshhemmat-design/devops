# 05 — detection: it has to live somewhere the attacker cannot reach

## The rule that everything else follows

If the account that generates the logs is the account that stores them, then `AdministratorAccess`
in that account is enough to erase the evidence. Detection services therefore live in a
**separate security account** and receive from the others:

```
workload accounts                      security account
  CloudTrail  ──── org trail ────────▶  immutable S3 bucket (object lock, KMS, TLS-only)
  GuardDuty   ──── delegated admin ──▶  findings, aggregated
  Security Hub ── aggregator ────────▶  one score for every account
  Config      ──── aggregator ───────▶  resource history across accounts
  VPC flow    ──── to CW/S3 ─────────▶  flow log archive
```

An SCP (`policies/scp/03-protect-detection-and-logging.json`) denies the operations that
would disable any of it: `cloudtrail:StopLogging`, `guardduty:DeleteDetector`,
`securityhub:DisableSecurityHub`, `config:StopConfigurationRecorder`, `kms:ScheduleKeyDeletion`.

## CloudTrail: the trail is the least interesting part

Three things matter more than enabling it:

1. **Organization trail**, created in the management account, covering every account
   including future ones. A per-account trail misses the account nobody configured.
2. **Log file validation** on — it produces a digest file per hour, so tampering is
   detectable. Without it, a modified trail looks normal.
3. **The bucket is the target.** Object Lock (compliance mode), versioning, SSE-KMS with a
   key the workload accounts cannot use for decryption, and a bucket policy that denies
   `s3:DeleteObject` except to a break-glass role — which is `policies/s3/cloudtrail-bucket-policy.json`.

Management events are on by default. **Data events are not**, and they are the ones that
answer "who read this object?" — `s3:GetObject` and `dynamodb:GetItem` cost ~$0.10 per
100k events, so enable them for the sensitive buckets only, not for everything.

## GuardDuty: what it is actually good at

| Finding family | Signal |
|---|---|
| `Recon:IAMUser/*` | API enumeration from a new user agent or location — the first thing a stolen key does |
| `UnauthorizedAccess:IAMUser/MaliciousIPCaller` | API calls from a known-bad IP |
| `CredentialAccess:IAMUser/*` | `GetSecretValue`, `GetParameter` bursts |
| `Exfiltration:S3/*` | object reads far above baseline |
| `CryptoCurrency:EC2/*` | the mining finding, usually the first sign of a compromised instance |
| `Persistence:IAMUser/*` | role trust policy changes, new access keys |

It is a **baseline + anomaly** product: 7–14 days of learning before it is useful, and its
findings are leads, not verdicts. The `Recon` findings in particular fire on legitimate
tooling (a new CI runner with a new user agent) — suppress by rule, not by disabling.

Automate the first response for the three findings that are never legitimate:

```
GuardDuty finding (CryptoCurrency / MaliciousIPCaller / CredentialAccess)
  → EventBridge rule → Lambda:
      1. attach an explicit-deny policy to the role / deactivate the key
      2. snapshot the attached EBS volumes
      3. tag the instance `quarantine=true` and move its SG to deny-all
      4. post to the incident channel with the finding JSON
```

The value is the first 10 minutes, before a human wakes up. `runbooks/account-compromise.md`
is the human half of that.

## Security Hub: standards as a backlog, not a score

`AWSFoundationSecurityBestPractices` and `CIS AWS Foundations` generate hundreds of findings.
Two of its controls are worth more than the rest combined:

- **`S3.8`** — Block Public Access on every bucket
- **`IAM.8`** — no access keys older than 90 days (with `05-deny-long-lived-credentials` in
  place, this should be empty)

Treat the score as a trend line. New controls appear as AWS adds them, so a repo that
"reached 100%" is a repo that stopped looking.

## Config: the resource history you will want during a review

Two rules that pay for themselves:

| Rule | Catches |
|---|---|
| `required-tags` on `AWS::EC2::Instance`, `AWS::RDS::DBInstance` | untagged spend, and the "who owns this" question |
| `restricted-ssh` / `restricted-common-ports` | a security group opened to `0.0.0.0/0` — the most common real incident |

Config evaluates **on change**, so it also gives you "what did this security group look like
on Tuesday" — the question CloudTrail answers in JSON that nobody wants to read.

## The gaps, named

| Gap | Reality |
|---|---|
| GuardDuty does not read your application logs | it is network/API level. App-level detection is your SIEM |
| Security Hub findings are per-account unless you aggregate | the aggregator is a separate resource in the security account |
| CloudTrail data events cost real money | enable per-bucket, not globally |
| Nobody reads findings at 3am | the EventBridge→Lambda path is the only detection that acts. Everything else is a dashboard |
| Detection has no teeth without a response procedure | `runbooks/account-compromise.md` — practised, not written |
