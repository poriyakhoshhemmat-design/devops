# 07 — reliability: RTO, RPO, and what actually fails over

## The two numbers, defined once

| | Meaning | Decided by |
|---|---|---|
| **RTO** | how long until the service works again | detection + decision + restore time |
| **RPO** | how much data you can lose | replication lag, backup frequency, WAL shipping |

"High availability" is not a number. A Multi-AZ RDS gives an RTO of ~2 minutes for an AZ
failure and an RPO of ~0 (synchronous replication). A cross-region read replica has an RPO of
seconds-to-minutes and an RTO of 10–30 minutes including DNS. Those are different products and
they belong in different rows of the same table:

| Failure | Mechanism | RTO | RPO |
|---|---|---|---|
| process crash | restart / health check | seconds | 0 |
| instance loss | ALB + ASG / Multi-AZ failover (60–120 s) | ~2 min | 0 |
| AZ loss | Multi-AZ everywhere + per-AZ NAT | ~2 min, no action | 0 |
| region loss | cross-region replica + Route53 failover | 15–60 min, **with a decision** | seconds–minutes |
| data corruption (bad deploy) | PITR | 30–90 min | the PITR window you choose |
| ransomware / account compromise | immutable backups + a clean account | hours–days | the last clean backup |

## What Multi-AZ does not protect against

- **A bad deploy.** Multi-AZ replicates the mistake to the standby instantly. Only PITR and
  tested restores cover it.
- **A logical delete.** `DELETE FROM orders` with no `WHERE` is replicated in milliseconds.
- **A quota.** An account-level limit (e.g. `EC2 instance limit`) is the same in both AZs.
- **A control-plane event.** EKS API unavailability affects every AZ of that cluster
  simultaneously; the workloads keep running, but nothing can be changed.

## The AZ-failure checklist

Multi-AZ is claimed by many architectures and true for few. The test is mechanical:

| Component | Multi-AZ? | How you know |
|---|---|---|
| compute | ≥ 2 AZs in the ASG/node groups, and the capacity is real (not `desired = 1`) | `aws autoscaling describe-auto-scaling-groups --query 'AutoScalingGroups[].AvailabilityZones'` |
| database | Multi-AZ on, or Aurora | `aws rds describe-db-instances --query 'DBInstances[].MultiAZ'` |
| cache | Multi-AZ on the cluster | ElastiCache `MultiAZ: Enabled` |
| NAT | one per AZ (or a NAT in each AZ the private subnets use) | this repo's module: `nat_per_az = true` |
| load balancer | ALB is multi-AZ by definition | but check the *targets* are in ≥ 2 AZs |
| DNS | Route53 is global | nothing to do |
| stateful pods | PVCs in a zone-aware StorageClass, and a pod that can be rescheduled elsewhere | EBS is zonal: a pod bound to a volume cannot follow its AZ |

The last row is the one Kubernetes operators miss: `ReadWriteOnce` EBS volumes are **zonal**.
A pod with a PVC cannot be scheduled into another AZ, so a "multi-AZ cluster" with one
volume-backed pod per replica has an AZ affinity nobody documented.

## Multi-region: three shapes and what each costs

| Shape | What runs in DR | RTO | Cost | Use when |
|---|---|---|---|---|
| **backup & restore** | nothing until needed | hours | storage only | the default. Most systems do not need more |
| **pilot light** | data replicated, a minimal stack defined in IaC | 30–60 min | ~10–15% | a real RTO requirement without a real budget |
| **warm standby** | a scaled-down full stack | 5–15 min | ~40–50% | RTO measured in minutes |
| **active/active** | both regions serve | ~0 (but a data-model problem) | ~200% | only if the data model is actually multi-master |

The honest column is the last one: **active/active is a data-model decision, not an
infrastructure one.** Two regions writing to one primary database is warm standby with extra
steps; two primaries need conflict resolution, and that is an application change.

## Route53 failover: the three details that decide whether it works

```hcl
resource "aws_route53_health_check" "primary" {
  fqdn              = "api.eu-central-1.example.com"
  port              = 443
  type              = "HTTPS"
  resource_path     = "/healthz"
  failure_threshold = 3
  request_interval  = 10        # seconds
  # Region checkers are OUTSIDE your regions. A check on the same infrastructure it
  # monitors goes red with it, which turns a regional outage into a global one.
}

resource "aws_route53_record" "api" {
  set_identifier  = "primary"
  failover_routing_policy { type = "PRIMARY" }
  health_check_id = aws_route53_health_check.primary.id
  # ...
}
```

1. **Health checks are global**, not per-region. Do not build one that targets an internal
   endpoint (it cannot reach a private IP), and do not add a check that depends on the region
   it is checking.
2. **TTL is your failover time floor.** A 300 s TTL with a 30 s health check is a 5-minute
   outage minimum. 60 s is the usual compromise with DNS caching by resolvers.
3. **A failover record needs a secondary.** Without one, a failed health check removes the
   record and returns NXDOMAIN — an outage with a confusing symptom.

## The restore drill, which is the only real test

Quarterly, in writing, with the elapsed time recorded:

```
1. Pick a service at random (not the one you practised last time).
2. Restore its database to a point 2 hours ago into a scratch account.
3. Deploy the service from git into that account, pointing at the restored database.
4. Measure: first successful request.
5. Destroy the scratch environment.
6. Fix the runbook where it was wrong. It always is.
```

Step 3 is where most drills fail: the database restores fine and the *service* needs secrets,
IAM, DNS and an image that no longer exists in the registry. A backup strategy that ignores
the application is a database strategy.

## Alerting that matches the RTO

| Signal | Page? | Because |
|---|---|---|
| 5xx rate above SLO burn | yes | users are affected now |
| replication lag > RPO | yes | you are about to lose data you promised |
| backup job failed | yes | your RTO is now unbacked |
| certificate expiring in 14 days | ticket | eventually fatal, not now |
| disk at 70% | no | it is a trend; page at 85% |
| single AZ unhealthy | no, unless capacity is at risk | the design absorbs it — if it does not, the design is the bug |
