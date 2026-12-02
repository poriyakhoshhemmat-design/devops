# 00 — account structure: why more than one, and how guard rails actually compose

## The single most valuable split

One AWS account for everything means: a leaked CI key can delete production, a developer
poking at a lab resource can exhaust a quota that production depends on, every bill is one
number, and every SCP or IAM boundary you attach applies to everyone at once.

The minimum viable split, and the reasoning for each boundary:

| Account | Contains | Why separate |
|---|---|---|
| **management** | Organizations, SCPs, billing, Identity Center | the only account with `organizations:*`; nothing runs here. Compromise of a workload account cannot reach it |
| **security / log-archive** | CloudTrail org trail, GuardDuty delegated admin, Security Hub, Config aggregator | detection must not live in the account it is watching: an attacker with admin in prod cannot delete the logs they are generating |
| **network** | Transit Gateway, shared VPCs, Route53 Resolver rules, Direct Connect | one place where routing is decided, so two teams cannot create the same overlap |
| **prod** | production workloads | blast radius, and the only account where "break glass" procedures apply |
| **non-prod (dev/staging)** | everything else | a runaway script here is cheap; quotas, guardrails and IAM can be looser |
| **sandbox** | experiments | the account you can break without a ticket. Without one, people experiment in prod |

Six accounts is a lot for a small team. Three is the honest minimum: **management**,
**security**, and **workloads** — with prod/non-prod as separate *workload* accounts as soon
as there is anything to lose.

## Account vending

Do not create accounts by clicking. The account factory is code:

```
organizations/create-account  →  account id
     ↓ (event or poll)
baseline stack: CloudTrail role, Config recorder, GuardDuty enrollment, default VPC
     deleted, SCPs attached to the OU, IAM Identity Center permission sets assigned
     ↓
the account is usable, and identical to every other account in its OU
```

The part people skip is **deleting the default VPC**. It comes with `0.0.0.0/0`, a default
security group that allows all internal traffic, and public subnets — and if it exists,
something will eventually launch into it.

## SCPs: what they are, and the two things they are not

A service control policy is a **maximum** on permissions, not a grant. The effective
permission is the intersection of:

```
SCP (all levels, from root OU down) ∩ identity policy (or boundary) ∩ resource policy
                              − explicit deny anywhere
```

Two consequences that surprise people:

1. **An SCP cannot grant.** `Allow` in an SCP only matters relative to other SCPs. Attaching
   `{"Effect":"Allow","Action":"*"}` to an OU does nothing beyond removing other denies.
2. **Explicit deny always wins, everywhere.** That is why the guard rails in
   [`../policies/scp/`](../policies/scp/) are all Deny statements: they are the only form that
   cannot be overridden by a role with `AdministratorAccess`.

### The layering that works

| Level | Policy | Why there |
|---|---|---|
| Root | nothing (or FullAWSAccess only) | a deny at root applies to every account including the management account, and you will lock yourself out |
| `Security` OU | `03-protect-detection-and-logging` | security accounts need to *keep* the ability to manage trails; the deny protects against accidental shutdown |
| `Workloads` OU | `01`, `02`, `04`, `05` | root user, region lock, IMDSv2, no long-lived keys |
| `Sandbox` OU | `02` only | region lock spares the bill; everything else is a learning opportunity |

The region lock (`02-deny-outside-regions.json`) is the single highest-value SCP: it caps
the blast radius of a compromised key to two regions, keeps the bill predictable, and stops
the "why is there a `us-east-1` bucket?" question permanently.

### The lockout risk, stated

An SCP is inherited and enforced by AWS. If you deny `iam:*` at the OU level, nobody in any
account under that OU can create a role — **including the role that would undo it**. The way
out is to sign in as the management account root (which is not subject to workload-OU SCPs)
and detach the policy.

Before attaching anything to an OU:

```bash
# what would this deny? simulate it against a real principal
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::123456789012:role/PlatformAdmin \
  --action-names iam:CreateRole ec2:RunInstances \
  --resource-arns "*"

# attach to a test account first, then the OU
aws organizations attach-policy --policy-id p-xxxx --target-id <test-account-id>
```

`docs/field-notes.md` in the repository root records the general form of this mistake; here
it is specific: **every SCP in this directory was written to be attachable without locking
out the account that administers it**, which is why `05` excludes `role/break-glass` and
`OrganizationAccountAccessKey`.

## The management account rules

The management account cannot be constrained by SCPs from within itself in a useful way,
so its hygiene is procedural:

- **No access keys.** Ever. If one exists, rotate it today.
- **Root: hardware MFA**, stored offline, used for the three tasks that require it
  (changing the root email, closing the account, restoring a break-glass IAM access).
- **No workloads.** An account that runs nothing has nothing to exfiltrate.
- **Billing access delegated** to a separate account (`budgets:*` in an SCP is allowed for
  exactly this reason), so finance does not need console access here.

## What breaks in practice

| Symptom | Cause |
|---|---|
| `AccessDenied` on an action the role clearly allows | an SCP at a higher OU denies it. `aws organizations list-policies-for-target --target-id <acct>` then read every policy: the deny is not in the role |
| A new service fails only in one account | that account is in a different OU, or has an SCP written before the service launched (the classic: region lock without the new global service in `NotAction`) |
| Cannot create a CloudTrail in the security account | the SCP `03` denies `cloudtrail:UpdateTrail` — intended, and it means the trail must be created before the SCP is attached, or with a break-glass role |
| `You have exceeded the maximum number of accounts` | Organizations quota (default 10, soft). The fix is a quota increase, not a new strategy |
