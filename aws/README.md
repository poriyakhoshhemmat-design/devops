# aws

The cloud half of this repository. Everything here is about the four things that decide
whether an AWS account is an asset or a liability: **account boundaries**, **the network
bill**, **who can assume what**, and **whether the backups were ever restored**.

Written from the position that managed services do not remove the hard part — they move it.
RDS does not remove replication, it makes the failure mode different. EKS does not remove
Kubernetes, it adds a control plane you cannot `ssh` into and a VPC CNI that runs out of IPs
at the worst possible moment.

```
aws/
├── terraform/
│   ├── modules/network/     VPC, 3 tiers × 3 AZ, endpoints instead of NAT where possible
│   ├── modules/state/       the S3 + DynamoDB bootstrap that has to exist before anything
│   └── environments/prod/   the composition: providers, backend, module calls
├── policies/
│   ├── scp/                 the guard rails that survive a compromised admin
│   ├── iam/                 GitHub OIDC trust, permissions boundary, cross-account read
│   └── s3/                  TLS-only, CloudTrail immutability
├── scripts/                 preflight, policy audit, terraform cost/foot-gun audit
├── runbooks/                region failover, account compromise, state lock
├── docs/                    the eight documents below
└── Makefile
```

## The documents

| Doc | The question it answers |
|---|---|
| [00-account-structure](docs/00-account-structure.md) | why more than one account, and how SCPs actually compose |
| [01-network](docs/01-network.md) | the VPC, and the three line items that quietly cost more than the instances |
| [02-identity](docs/02-identity.md) | roles, OIDC instead of keys, boundaries, and the policy-evaluation order |
| [03-eks](docs/03-eks.md) | EKS specifics that bite: CNI IP exhaustion, Pod Identity vs IRSA, upgrade order |
| [04-data](docs/04-data.md) | Multi-AZ vs Aurora, PITR, S3 Object Lock, and the backup that was never restored |
| [05-security](docs/05-security.md) | detection that lives in a different account from the workload |
| [06-cost](docs/06-cost.md) | NAT, cross-AZ transfer, CloudWatch Logs — the recurring surprises |
| [07-reliability](docs/07-reliability.md) | RTO/RPO, multi-AZ vs multi-region, what actually fails over |
| [08-troubleshooting](docs/08-troubleshooting.md) | 403 on S3 with a correct policy, and eight other real ones |

## What is executable here

No AWS credentials exist in the environment this was written in, and **nothing in this
directory has been applied to an account**. That is stated rather than implied:

| Gate | What it proves |
|---|---|
| `tofu init -backend=false && tofu validate` | the modules and the composition are type-correct against the real AWS provider — this is the check that catches a wrong attribute name or a missing required argument |
| `tofu fmt -check -recursive` | canonical formatting, i.e. a diff that contains only intent |
| `scripts/check-policies.py` | every SCP/IAM/bucket policy is valid JSON **and** carries the properties that matter: explicit `Deny` with a `Principal`, no `Allow` with `Action: "*"` on `Resource: "*"`, a `Sid` on every statement, and no `NotAction` (which is how a deny becomes a hole) |
| `scripts/audit-terraform.sh` | static foot-gun audit: a NAT gateway per AZ, a public CIDR of `0.0.0.0/0` on a data route, a bucket without `prevent_destroy`, a missing tag block |
| `scripts/preflight.sh` | exits **2** with a reason when the AWS CLI or credentials are absent — it never reports "ok" without having asked AWS something |

What none of that proves: that the design is right for your account, that the quotas hold,
or that a restore works. `docs/04-data.md` ends with the only test that answers the last one.

**Known limitation in the policy gate:** `check-policies.py` applies one rule set to every
document, so a trust policy (which has a `Principal` and no `Resource`) and a permissions
boundary (which has a `Resource` and no `Principal`) are each reported once for a missing field
that their document type does not require. Four findings, all noise. The fix is to classify the
document first; until then read this gate as "everything else, plus four known false
positives".

## Order of operations (first account)

```bash
# 1. bootstrap state — this stack cannot be managed by the state it creates
cd terraform/modules/state && tofu init && tofu apply     # S3 + DynamoDB lock, object-lock on

# 2. network + guard rails
cd ../../environments/prod
cp prod.tfvars.example prod.tfvars                        # real CIDRs, real account ids
tofu init && tofu plan -var-file=prod.tfvars

# 3. SCPs are applied by Organizations, not by Terraform here: an SCP that denies
#    iam:CreateRole stops the apply that would attach it. See docs/00.
aws organizations attach-policy --policy-id <id> --target-id <ou-id>

# 4. verify from inside the account, not from the console
./scripts/preflight.sh
aws ec2 describe-vpc-endpoints --query 'VpcEndpoints[].VpcEndpointType' | sort | uniq -c
```

## Cost warning, before anything is applied

The network module in this directory creates, per environment: one VPC, three NAT gateways
(one per AZ — a single NAT is cheaper and turns an AZ failure into an outage), and a VPC
endpoint set. At list prices that is roughly **$100/month before a single instance runs**,
dominated by NAT ($0.045/hour each plus $0.045/GB processed) and interface endpoints
($0.01/hour each per AZ). `docs/06-cost.md` has the arithmetic and the alternatives — a
single NAT in a lab, gateway endpoints (free) for S3/DynamoDB, and interface endpoints only
for the services actually in the data path.
