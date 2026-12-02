# Runbook — regional failover

**Trigger:** the primary region is degraded or unavailable (control plane errors, widespread
5xx, a regional service outage), and the RTO for the affected service has been exceeded.

**Not a trigger:** one AZ. Multi-AZ absorbs that; if it did not, that is the bug to fix.

---

## 0. Decide, in five minutes, with the numbers in front of you

| Question | If no |
|---|---|
| Is the DR data actually replicating? (`aws rds describe-db-instances --region <dr>`) | failover will lose more than the RPO. Say so before proceeding |
| Is the DR stack deployable from git right now? | a pilot light is only useful if it was built by the same pipeline |
| Does anyone have credentials in the DR region? | an SSO permission set or a break-glass role must already exist there |
| Is the failure regional, or is it our account? | if it is one service in one region, a regional failover is a self-inflicted multi-hour outage |

Write the decision (and the time) in the incident channel **before** the first command. A
failover that starts without a stated objective is usually run twice.

## 1. Database — promote, and know what you lose

```bash
# read replica → standalone primary (this is irreversible: the replica stops following)
aws rds promote-read-replica \
  --db-instance-identifier prod-db-dr \
  --region eu-west-1 \
  --backup-retention-period 14

# watch it, do not poll the console
aws rds describe-db-instances --db-instance-identifier prod-db-dr --region eu-west-1 \
  --query 'DBInstances[0].DBInstanceStatus'   # available
```

`promote-read-replica` **breaks replication**. If the primary comes back, it is now a separate
database with divergence — it must not be reattached without a reconciliation plan. Decide
this before promoting, not after.

Aurora is different and better here: `failover-db-cluster` on a global database promotes the
secondary cluster in ~1 minute and keeps the replication relationship.

## 2. Compute — bring the standby up to size

```bash
# pilot light: scale the DR node group from its minimum to production capacity
aws eks update-nodegroup-config --cluster-name prod --nodegroup-name workers-dr \
  --region eu-west-1 --scaling-config minSize=3,maxSize=12,desiredSize=6

# verify the workloads scheduled, and that images pulled (the registry must be reachable
# from DR - a cross-region ECR pull is a real dependency people forget)
kubectl --context prod-dr get pods -A | grep -v Running
```

## 3. DNS — the actual cutover

```bash
# look at the record before changing it; a typo here is a global outage
aws route53 list-resource-record-sets --hosted-zone-id <zone> \
  --query "ResourceRecordSets[?Name=='api.example.com.']"

# failover records: swap the primary/secondary by changing which one the health check
# reports healthy, or by flipping the record type. With a failover policy, the clean
# method is to disable the primary record:
aws route53 change-resource-record-sets --hosted-zone-id <zone> --change-batch file://flip.json
```

```json
{"Changes": [{"Action": "UPSERT", "ResourceRecordSet": {
  "Name": "api.example.com.", "Type": "A", "SetIdentifier": "primary",
  "Failover": "PRIMARY", "TTL": 60,
  "ResourceRecords": [{"Value": "203.0.113.10"}],
  "HealthCheckId": "00000000-0000-0000-0000-000000000000",
  "Weight": 0
}}]}
```

Remember the TTL: with 60 s TTL, some resolvers hold the old answer for minutes. That is the
floor of your RTO, and it is why the TTL is decided in the design, not during the incident.

## 4. Verify from outside

```bash
# from a network that is not the DR region, so you test what users see
curl -sS -o /dev/null -w '%{http_code} %{time_total}\n' https://api.example.com/healthz
dig +short api.example.com

# the data is the data: a wrong replica lag shows up here, not in the dashboard
psql "$DR_DSN" -c 'select max(created_at) from orders;'
```

## 5. While DR is primary

| Thing | Action |
|---|---|
| Backups | confirm they are running in DR **immediately** — a promoted replica with backups off has zero protection |
| monitoring | point the alerts at DR; a silent DR is worse than a broken one |
| SCPs | they are account-level, not regional: nothing to change |
| cost | DR runs at full size now. Say so in the channel; it is not a surprise to discover at month end |
| the old region | **do not fail back the same day.** Failback is a planned migration with a maintenance window |

## 6. Failback (days later, planned)

1. Rebuild the old primary as a replica of DR (`create-db-instance-read-replica`).
2. Wait for lag ≈ 0 **and** verify a row count on both sides.
3. A maintenance window: stop writes, promote the replica, flip DNS, resume.
4. Record: RTO actual, RPO actual (the lag at promotion), and what the runbook got wrong.

## Post-incident

The four questions that produce a real postmortem: what was the detection time, the decision
time, the execution time, and the verification time. The gap between detection and decision
is usually the largest, and it is a documentation problem, not an engineering one.
