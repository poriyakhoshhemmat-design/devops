# Runbook — suspected account compromise

**Trigger:** a GuardDuty finding in the `CredentialAccess`, `Exfiltration`, `CryptoCurrency`
or `Persistence` family; an unexpected root login; a CloudTrail gap; a bill spike with no
deploy.

**Assumption that governs everything below:** the attacker may have `AdministratorAccess`.
Therefore the containment is done **from the management/security account**, not from the
compromised one, and nothing is deleted until it has been captured.

---

## 1. The first ten minutes (containment, in this order)

```bash
# From the SECURITY account with a break-glass role. Assume the compromised account.
aws sts assume-role --role-arn arn:aws:iam::<compromised>:role/security-break-glass \
  --role-session-name incident-$(date +%s)

# 1a. kill the credentials you can see
aws iam list-access-keys --user-name <suspect>          # then update-access-key --status Inactive
aws iam list-roles --query 'Roles[?RoleLastUsed.LastUsedDate>=`2026-01-01`]'
#     and for each: capture the trust policy before changing it
aws iam get-role --role-name <suspect> --query 'Role.AssumeRolePolicyDocument' > evidence-<role>.json

# 1b. deny everything, without deleting anything: attach an explicit deny to the account
#     (this is reversible, and reversible is the whole point)
aws organizations attach-policy --policy-id <deny-all-except-security> --target-id <compromised>
```

The deny-everything SCP is the single most effective action: it applies to every principal in
the account instantly, including ones you have not found, and it is removed with one command
when the forensics are done.

```json
{"Version":"2012-10-17","Statement":[
 {"Sid":"Containment","Effect":"Deny","Action":"*","Resource":"*",
  "Condition":{"ArnNotLike":{"aws:PrincipalArn":[
    "arn:aws:iam::<compromised>:role/security-break-glass"]}}}]}
```

## 2. Preserve evidence before cleaning

| What | Where |
|---|---|
| CloudTrail (the org trail in the security account) | already immutable — do not touch it |
| GuardDuty findings | `aws guardduty list-findings --detector-id <id>` and export the JSON |
| VPC flow logs | copy the relevant hours to an evidence bucket |
| EBS volumes of the suspect instance | **snapshot first**, terminate later. A terminated instance's volume is gone |
| IAM state | `aws iam get-account-authorization-details > iam-snapshot.json` — the full picture, one call |
| S3 access logs, if enabled | the security account's bucket |

A cleanup that precedes the snapshot destroys the only record of what was taken.

## 3. Find the entry point (do not skip; it will be used again)

```bash
# What did the attacker do first? CloudTrail, oldest first, from their identity.
aws cloudtrail lookup-events --region eu-central-1 \
  --lookup-attributes AttributeKey=Username,AttributeValue=<suspect> \
  --start-time "$(date -u -d '7 days ago' +%FT%TZ)" \
  --query 'Events[].{T:EventTime,N:EventName,S:SourceIPAddress}' --output table | head -40
```

The usual entry points, and the tell in CloudTrail:

| Entry | Tell |
|---|---|
| leaked access key | `GetCallerIdentity` from a new ASN/IP, then enumeration (`Describe*`, `List*`) |
| OIDC misconfiguration | `AssumeRoleWithWebIdentity` with a `sub` that is not your repo (no `sub` condition at all) |
| compromised instance | IMDS credential theft: the same role used from an external IP |
| a dependency in CI | a new workflow run that assumes a role, then `PutRolePolicy` |
| phishing / SSO | a new device enrolment in Identity Center |

## 4. Eradicate and rebuild — do not clean

An account that had admin access is not cleaned, it is rebuilt:

1. New account from the account factory (it is code — that is why it is code).
2. Restore data from a backup taken **before** the first suspicious event.
3. Rotate everything that could have been read: database passwords, API keys, KMS grants,
   TLS private keys, webhook secrets.
4. Re-attach SCPs and re-run the security baseline.
5. Only then remove the containment SCP from the old account and close it.

The step people resist is 3. If the attacker had `s3:GetObject` on the Secrets bucket, every
secret in it is compromised, whether or not it appears in the logs.

## 5. Verify the containment actually contained

```bash
# from OUTSIDE the account, with a credential known to be compromised
aws sts get-caller-identity      # expect AccessDenied
aws s3 ls s3://acme-app-assets   # expect AccessDenied

# and confirm the deny is enforced, not merely reported
aws iam simulate-principal-policy --policy-source-arn <compromised role> \
  --action-names s3:GetObject --resource-arns 'arn:aws:s3:::acme-app-assets/*'
#   EvalDecision: explicitDeny
```

## 6. The postmortem questions

- How long between the first malicious API call and the first alert? (GuardDuty is minutes;
  a human reading a dashboard is hours.)
- Did the SCPs do what they claim, or were they attached to the wrong OU?
- Was there an access key that should not have existed? (`05-deny-long-lived-credentials` is
  the control; verify it is attached.)
- Did the attacker reach the security account? If yes, the whole model is wrong and the
  detection has to move again.

## Prevention, in order of effect

1. No long-lived credentials anywhere (SCP `05` + OIDC for CI).
2. Root user with hardware MFA and no access keys.
3. `sub`-pinned OIDC trust (the hole in `policies/iam/github-actions-oidc-trust.json` is
   closed; the common version is not).
4. GuardDuty org-wide with automated first response for the three never-legitimate findings.
5. CloudTrail with log file validation and an immutable bucket, in a separate account.
