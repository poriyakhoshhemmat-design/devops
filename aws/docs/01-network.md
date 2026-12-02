# 01 — network: the VPC, and the three line items that cost more than the instances

## The shape

```
                        ┌────────────── VPC 10.20.0.0/16 ──────────────┐
                        │                                               │
   AZ-a                 │   AZ-b                    AZ-c                │
   ┌─────────────┐      │   ┌─────────────┐        ┌─────────────┐      │
   │ public /24  │←IGW─┐ │   │ public /24  │        │ public /24  │      │
   │  NAT-a      │      │   │  NAT-b      │        │  NAT-c      │      │
   ├─────────────┤      │   ├─────────────┤        ├─────────────┤      │
   │ private /24 │──────┘   │ private /24 │        │ private /24 │      │
   │  workloads  │          │  workloads  │        │  workloads  │      │
   ├─────────────┤          ├─────────────┤        ├─────────────┤      │
   │ data /24    │  no default route        │      │ data /24    │      │
   │ RDS/cache   │          │             │        │             │      │
   └─────────────┘          └─────────────┘        └─────────────┘      │
                        │  endpoints: s3, dynamodb (free),             │
                        │  ecr/logs/sts/kms/secretsmanager (paid)       │
                        └───────────────────────────────────────────────┘
```

Three tiers by **reachability**, not by team: public (has an internet route), private (egress
via NAT), data (no default route at all — the route table proves it, so an engineer cannot
"just add" a NAT route without a plan diff).

## The cost structure nobody expects

At list prices, and these move — check them, but the ratios are stable:

| Item | Price | What it means here |
|---|---|---|
| NAT gateway | ~$0.045/hour ≈ **$33/month each** | 3 AZs = ~$98/month idle, before a byte of traffic |
| NAT data processing | ~$0.045/GB | 1 TB/month through NAT ≈ **$45** — often more than the instances |
| Interface endpoint | ~$0.01/hour per AZ each | 6 endpoints × 3 AZs ≈ **$13/month** |
| Gateway endpoint (S3/DynamoDB) | **free** | the reason S3 traffic must never go through NAT |
| Cross-AZ data transfer | ~$0.01/GB each direction | a chatty service pair split across AZs pays $0.02/GB round trip |
| Public IPv4 address | ~$0.005/hour ≈ **$3.65/month** | every NAT, ALB and EIP |

The design decisions that follow:

1. **Gateway endpoints for S3 and DynamoDB, always.** They are free, they remove the biggest
   data flow from NAT, and they are created in the module by default.
2. **Interface endpoints only for what is in the data path** — ECR (image pulls!), logs,
   STS, KMS, Secrets Manager. Every image pull from a private subnet otherwise goes through
   NAT and is billed per GB; on a cluster doing rolling deployments that is a real number.
3. **One NAT per AZ in production.** A single shared NAT is ~2/3 cheaper and converts an AZ
   event into an egress outage for the entire VPC. In a lab, take the cheap option — the
   module has `nat_per_az = false` for exactly that.

## CIDR planning, before anything else

| Overlap with | Consequence |
|---|---|
| office VPN | you cannot reach the VPC from the office, or vice versa, and the fix is re-addressing one side |
| another VPC | peering fails outright; Transit Gateway needs non-overlapping attachments |
| the other cloud | site-to-site VPN comes up but routes are ambiguous |
| an acquired company | the migration project nobody scoped |

Pick a scheme and write it down (`10.20.0.0/16` for prod eu, `10.21.0.0/16` for prod dr,
`10.40.0.0/16` for non-prod). The module refuses a prefix shorter than /16 because a /24
VPC cannot hold three tiers × three AZs with room to grow.

## VPC endpoints: the part that is a security control, not a cost optimisation

An endpoint changes *routing*: traffic to `s3.eu-central-1.amazonaws.com` from a private
subnet goes to the endpoint's ENI instead of through NAT. Two consequences:

- **The bucket policy can require it.** `aws:sourceVpce` conditions mean a bucket is
  readable only from inside the VPC, even if the credentials leak.
- **Flow logs show VPC-internal traffic**, so "did the database call out?" has an answer.

```json
{
  "Sid": "DenyOutsideTheVpcEndpoint",
  "Effect": "Deny",
  "Principal": {"AWS": "*"},
  "Action": "s3:*",
  "Resource": ["arn:aws:s3:::acme-internal", "arn:aws:s3:::acme-internal/*"],
  "Condition": {"StringNotEquals": {"aws:sourceVpce": "vpce-0abc123"}}
}
```

Note what this does not do: it does not stop an instance in the VPC from using the bucket,
and it does not survive someone deleting the endpoint. It is a boundary, not a lock.

## Multi-account networking

| Option | When | Trade |
|---|---|---|
| **VPC peering** | 2–3 VPCs, stable | n(n−1)/2 connections, non-transitive (A↔B and B↔C does not give A↔C), no central egress |
| **Transit Gateway** | 4+ VPCs, or shared egress | one hub, transitive, per-attachment hourly + per-GB. The cost surprises people at ~$0.05/GB |
| **Shared VPC (one VPC, many accounts)** | strong central control | subnets are delegated; the network team becomes a ticket queue |
| **PrivateLink** | consuming a service, not a network | one-way, no routing overlap, the only option across organisations |

The hub-and-spoke TGW with a central egress VPC is the standard three-account-and-up
pattern: spokes have no NAT at all, their default route points at the TGW, and the egress
VPC owns the NATs and the firewall. It is also the design that makes "who allowed this
outbound connection?" answerable in one place.

## DNS

- **Route53 private hosted zones** per VPC for internal names; associate, don't duplicate.
- **Resolver rules** shared through the network account so every VPC resolves
  `*.internal` the same way — otherwise each team invents `db.local`.
- **The `*.amazonaws.com` endpoints resolve to the endpoint ENI** only if
  `private_dns_enabled = true` (the module sets it). Without it, the endpoint exists and
  nothing uses it — the most common "why is NAT traffic still high?" answer.

## Verification, from inside the VPC

```bash
# which route does this actually take?
aws ec2 describe-route-tables --filters Name=vpc-id,Values=<vpc> \
  --query 'RouteTables[].{Name:Tags[?Key==`Name`]|[0].Value,Routes:Routes[].DestinationCidrBlock}'

# is the endpoint really being used? (flow logs, not the console diagram)
aws logs filter-log-events --log-group-name /aws/vpc/<name>/flow \
  --filter-pattern 'dstAddr=52.219.'   # S3 prefix; if you see these, the gateway endpoint is not in the path

# and the check that catches a missing private DNS flag
aws ec2 describe-vpc-endpoints --query 'VpcEndpoints[].{Svc:ServiceName,Dns:PrivateDnsEnabled}'
```
