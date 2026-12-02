# 02 — identity: roles, OIDC instead of keys, and the evaluation order that explains every 403

## The evaluation order (learn this once, diagnose 90% of AccessDenied)

```
1. explicit Deny anywhere        → denied, full stop (SCP, identity policy, boundary, resource policy)
2. SCP allows? (all levels)      → if not, denied
3. resource policy allows?       → for cross-account and some services, this alone can be enough
4. identity policy OR boundary   → must allow (intersection when a boundary exists)
5. session policy                → if assuming a role with a session policy, it further restricts
```

Two facts that follow and are constantly re-learned:

- **A boundary cannot grant.** `PermissionsBoundary = X` means "at most X". If the identity
  policy does not also allow it, the answer is no.
- **Cross-account access needs both sides.** The role's trust policy must allow the caller's
  account, and the caller must have `sts:AssumeRole` on the role ARN. One-sided trust is the
  most common cross-account failure.

## No long-lived access keys

`aws/policies/scp/05-deny-long-lived-credentials.json` denies `iam:CreateUser`,
`iam:CreateAccessKey` and `iam:CreateLoginProfile` everywhere except a break-glass role.
That is the enforcement; the design is:

| Caller | Mechanism |
|---|---|
| humans | IAM Identity Center (SSO) → permission sets → temporary credentials, MFA-enforced |
| CI (GitHub Actions) | OIDC federation → `sts:AssumeRoleWithWebIdentity`, no stored secret |
| workloads on EC2 | instance profile (IMDSv2 only) |
| workloads on EKS | EKS Pod Identity (or IRSA on older clusters) |
| other AWS accounts | cross-account role with an `ExternalId` condition |
| on-prem | IAM Roles Anywhere, not keys |

### The GitHub OIDC trust, and the hole in the common version

```json
"Condition": {
  "StringEquals": {"token.actions.githubusercontent.com:aud": "sts.amazonaws.com"},
  "StringLike": {
    "token.actions.githubusercontent.com:sub": [
      "repo:org/repo:ref:refs/heads/main",
      "repo:org/repo:environment:production"
    ]
  }
}
```

Without the `sub` condition, **any workflow in any repository of any GitHub organisation** can
assume the role — the provider is the same for everyone. That is not a hypothetical: it is
the default in most blog posts. The `aud` alone is not enough either; it says "this token is
for AWS", not "this token is for your repo".

Pin `sub` to the branch or, better, to a protected **environment** (`:environment:production`)
so the GitHub-side approval gate is what authorises the deploy.

## Permissions boundaries: how to hand out admin without handing out admin

The pattern: an admin role that can do anything *except* create identities outside the
boundary, and a boundary attached to every role a human or pipeline creates.

```
PlatformAdmin role
  ├─ identity policy: AdministratorAccess
  └─ boundary:        permissions-boundary.json   (denies iam:*, organizations:*, detection tampering)

Any role created by PlatformAdmin
  └─ boundary: same file  →  cannot escalate beyond it, even with AdministratorAccess
```

That works because the boundary is a *ceiling*: a role with `iam:CreateRole` can create a
role, but that role inherits the same boundary, so it cannot create a policy that removes
it. The escape is `iam:DeleteRolePermissionsBoundary` / `iam:PutRolePermissionsBoundary` —
which the boundary itself denies.

## Key policies are not IAM policies

A KMS key has its own policy. Access requires **both** the key policy and IAM (unless the key
policy delegates to IAM with `"Principal": {"AWS": "arn:aws:iam::123:root"}`).

The failure that costs hours: a role has `kms:Decrypt` in an identity policy, the key policy
does not mention it, and the error is `AccessDeniedException` on the *data* operation (S3
read, RDS start, Secrets read) — not on KMS, so nobody looks there.

```bash
aws kms get-key-policy --key-id <id> --policy-name default | jq .Statement[].Principal
```

## Human access that is auditable

- Permission sets per role, not per person. "Alice can deploy to prod" becomes "the
  `DeployProd` permission set, assigned to the `platform` group".
- **Session duration short** (1h for prod, 8h for dev). A 12-hour production session is a
  12-hour window for a stolen token.
- **Break-glass role** with a trust policy that requires MFA, a role name that appears in
  CloudTrail alerts, and a runbook that says what to do after using it.
- No `AdministratorAccess` for anyone by default. It is the role you assume when the boundary
  broke something, and it should be rare enough to notice.

## The troubleshooting table for identity

| Error | What it usually is |
|---|---|
| `AccessDenied` with a policy that clearly allows | an SCP (`organizations list-policies-for-target`) or a boundary |
| `AccessDenied` cross-account | one side only: trust policy *or* caller's `sts:AssumeRole`, never both |
| `Invalid principal in policy` | the role/user ARN does not exist yet — create the principal first, then the policy |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | `sub`/`aud` condition does not match, or the OIDC provider's thumbprint is stale |
| `An error occurred (AccessDenied) when calling the GetObject operation` after adding `kms:Decrypt` | the key policy still does not allow the role |
| Works in the console, fails from CI | the console session has permissions the assumed role does not; compare with `aws sts get-caller-identity` **in CI** |
| Works for one engineer, not another | they are in different permission sets, or one has a boundary from an earlier role |
