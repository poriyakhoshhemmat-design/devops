# 08 — troubleshooting: the errors that waste an hour each

Every entry is a real AWS failure mode with the one command that distinguishes it. The pattern
across all of them: the error is returned by a *different* service than the one you are
thinking about.

## IAM and access

| Symptom | Almost always | Check |
|---|---|---|
| `AccessDenied` on an action the policy clearly allows | an SCP above it | `aws organizations list-policies-for-target --filter SERVICE_CONTROL_POLICY --target-id <acct>` |
| `not authorized to perform sts:AssumeRole` | trust policy lacks the caller, or the caller lacks `sts:AssumeRole` | both sides: `aws iam get-role --role-name X` **and** the caller's policy |
| `AccessDenied` reading S3 despite a bucket policy that allows it | **KMS**: the key policy does not allow the role | `aws kms get-key-policy --key-id <kms> --policy-name default` |
| `InvalidToken` / `ExpiredToken` in CI | OIDC `sub` does not match the ref (a tag vs branch, a PR from a fork) | the `sub` claim in the failed token vs the condition |
| Works locally, fails in EKS | the pod uses the node role, not Pod Identity | `aws sts get-caller-identity` **from inside the pod** |
| `MalformedPolicyDocument: Policy contains a statement with one or more invalid principals` | role/user ARN does not exist yet | create the principal first |
| Console works, CLI gets 403 | different credentials | `aws sts get-caller-identity` in both |

The universal debugging tool for identity:

```bash
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::123456789012:role/MyRole \
  --action-names s3:GetObject \
  --resource-arns arn:aws:s3:::bucket/key \
  --context-entries ContextKeyName=aws:SecureTransport,ContextKeyValues=true,ContextKeyType=boolean
# returns allowed / implicitDeny / explicitDeny — explicitDeny names the policy that did it
```

## S3

| Symptom | Cause |
|---|---|
| `403 Forbidden` on a *public* bucket you just made public | Block Public Access at the **account** level overrides the bucket setting. Check both |
| `Access Denied` on `HeadObject` but `GetObject` works | the IAM policy grants `GetObject` but not `ListBucket`; a HEAD on a prefix needs `s3:ListBucket` |
| Uploads succeed, downloads 403 | the object is encrypted with a KMS key the reader cannot use |
| `PermanentRedirect` | wrong region in the endpoint; the bucket is elsewhere |
| Lifecycle rule never fires | the rule has both `Filter.Prefix` and `Filter.Tag` (they AND, so nothing matches) |
| Bucket size in console does not match the bill | incomplete multipart uploads, which bill as storage and appear nowhere obvious |
| `SlowDown` during a big upload | >3500 PUT/s or >5500 GET/s per prefix; spread across prefixes |

## Networking

| Symptom | Cause |
|---|---|
| Instance in a private subnet cannot reach the internet | route table has no `0.0.0.0/0` → NAT, or the NAT is in a *private* subnet |
| Cannot reach the instance from the VPC, security group looks right | **NACL**: stateless, needs both directions, and the default NACL allows all — a custom one usually does not |
| Half-open connections (TCP connects, request hangs) | MTU: VPN/TGW reduce it; TCP MSS clamping or path MTU discovery |
| `Endpoint` created, traffic still goes through NAT | `private_dns_enabled = false`, so the service name resolves to the public IP |
| Cross-VPC ping fails though peering is `active` | no route in *both* route tables, and overlapping CIDRs |
| Works from one AZ only | the route table association is per-subnet and one AZ's is wrong |
| TGW attachment up, no traffic | the TGW route table has no association → propagation is not routing |

```bash
# the four commands that answer "where does this packet go"
aws ec2 describe-route-tables --filters Name=vpc-id,Values=<vpc> --output table
aws ec2 describe-network-acls --filters Name=vpc-id,Values=<vpc> \
  --query 'NetworkAcls[].{Id:NetworkAclId,Entries:Entries[].{N:RuleNumber,E:RuleAction,C:CidrBlock}}'
aws ec2 describe-security-groups --group-ids <sg> --query 'SecurityGroups[].IpPermissions'
aws ec2 describe-vpc-endpoints --query 'VpcEndpoints[].{S:ServiceName,D:PrivateDnsEnabled}'
```

## EKS

| Symptom | Cause |
|---|---|
| Pod `ContainerCreating`, `failed to assign an IP address` | CNI IP exhaustion (see `03-eks.md`) |
| Node `NotReady` right after join | the node role lacks `AmazonEKSWorkerNodePolicy`, or the CNI add-on is incompatible |
| `0/N nodes available: Insufficient pods` | the ENI/pod limit, not CPU |
| `kubectl logs` works, `kubectl exec` fails | the node's security group blocks 10250 from the control plane |
| `Unauthorized` on a ServiceAccount with IRSA | the OIDC provider is missing, or the trust `sub` names the wrong namespace |
| Upgrade: node group replacement hangs | the ASG cannot drain because a PodDisruptionBudget blocks it |
| `Error from server (Forbidden)` only for some users | aws-auth / EKS access entries do not map that IAM principal |

## RDS / databases

| Symptom | Cause |
|---|---|
| Failover takes 10+ minutes | the instance is large and busy, or a long transaction is blocking; check `Replication` and the event log |
| `Cannot connect` after a failover | the app cached the old IP; the endpoint DNS changed (this is why you use the endpoint, not the IP) |
| Storage full | `FreeStorageSpace`; autoscaling has a maximum and it was reached |
| `Too many connections` | the app pool is per-instance and the instance count doubled; use RDS Proxy |
| Restore is slow | the instance class chosen for the restore, not the data size |
| PITR cannot reach "yesterday" | `backup_retention_period` is shorter than the gap |

## Cost anomalies, which are also troubleshooting

| Symptom | First guess |
|---|---|
| Bill doubled overnight | a NAT data spike (an S3 client bypassing the gateway endpoint) or CloudWatch Logs ingestion |
| Steady unexplained charge | EBS snapshots, idle EIPs, interface endpoints per AZ |
| Cost went up after "no changes" | a lifecycle rule stopped matching, or a snapshot copy to DR |
| Free tier exceeded on a new account | a NAT gateway and a public IPv4 are not in the free tier |

```bash
# what changed in the last 48 hours, by service
aws ce get-cost-and-usage --time-period Start=$(date -u -d '2 days ago' +%F),End=$(date -u +%F) \
  --granularity DAILY --metrics UnblendedCost --group-by Type=DIMENSION,Key=SERVICE \
  --query 'ResultsByTime[].Groups[?Metrics.UnblendedCost.Amount>`1`]'
```

## The order to debug anything in AWS

1. **Who am I** — `aws sts get-caller-identity`. Half of all "permission" problems are the
   wrong principal.
2. **What does AWS think the policy is** — `simulate-principal-policy` with `--context-entries`
   matching the real request.
3. **What does the resource policy say** — for KMS, S3, SQS, SNS, a resource policy can deny
   independently of IAM.
4. **Is there an SCP** — only after the first three, because it is the rarest of the four.
5. **Where does the packet go** — route table, NACL, security group, endpoint, in that order.
6. **Read the service's own log**, not CloudWatch metrics: RDS events, ELB access logs, VPC
   flow logs. Metrics tell you *that* it failed.
