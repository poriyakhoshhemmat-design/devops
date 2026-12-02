# 06 — cost: the six line items that are not the instances

Compute is the part everyone watches and, past a certain size, rarely the surprise. These are
the ones that appear in month two:

| # | Item | Typical shape | Why it is invisible |
|---|---|---|---|
| 1 | **NAT gateway** | $33/month each, ×AZs, plus $0.045/GB | it is "networking", and it idles at full price |
| 2 | **Cross-AZ transfer** | $0.01/GB each way, every hop | a three-tier app talking across AZs pays per call |
| 3 | **CloudWatch Logs** | $0.50/GB ingested, $0.03/GB stored/month | retention defaults to *never expire* |
| 4 | **EBS snapshots** | $0.05/GB/month, forever | nobody deletes the ones from the migration |
| 5 | **Idle EIPs and unattached volumes** | $3.65/month per IP, $0.08/GB-month | they are detached, so no instance is running |
| 6 | **Interface endpoints** | $0.01/hour per AZ each | six endpoints × three AZs is not nothing |

The arithmetic for a small "3-tier, 3-AZ" environment, at list prices:

```
3 NAT gateways                     3 × $32.85  = $ 98.55
NAT data (1 TB/month)              1000 × $0.045 = $ 45.00
6 interface endpoints × 3 AZ × 730h 18 × $7.30  = $131.40   ← the one people forget
CloudWatch Logs (100 GB/month)     100 × $0.50  = $ 50.00
EBS snapshots (500 GB)             500 × $0.05  = $ 25.00
                                                    -------
                                                    $350/month before compute
```

The interface endpoints deserve their own line because they are sold as a savings measure and
can cost more than the NAT traffic they replace. **Do not enable them by default; enable the
five that carry traffic and measure.**

## The decisions that actually move the bill

| Decision | Saving | Cost |
|---|---|---|
| Single NAT instead of per-AZ | ~$65/month | an AZ event becomes a VPC-wide egress outage |
| Gateway endpoints for S3/DynamoDB | large, if S3 traffic is significant | none — they are free |
| Interface endpoints for ECR only | removes image-pull NAT charges | ~$22/month for 1 endpoint × 3 AZ |
| Log retention 30 days instead of never | unbounded → fixed | you lose history; export to S3 first |
| S3 lifecycle to IA/Glacier after 30 days | ~70–80% on cold data | retrieval cost and latency |
| Savings Plans / Reserved | 30–60% on steady compute | 1–3 year commitment, and the wrong family is wasted |
| Graviton (arm64) | ~20% cheaper on-demand | rebuild every image |
| Spot for stateless workers | 60–90% | interruptions; needs a controller that handles them |

**Savings Plans break-even**: at 30% discount for a 1-year, no-up-front plan, the commitment
pays for itself at roughly 70% utilisation of the committed spend. Below that, on-demand is
cheaper. The analysis is a query, not an opinion:

```sql
-- Cost Explorer / CUR: how much of the last 90 days would the commitment have covered?
SELECT sum(line_item_unblended_cost) FROM cur
WHERE line_item_usage_type LIKE '%BoxUsage%'
  AND line_item_usage_start_date > current_date - interval '90' day;
```

Take 70% of that number, buy that commitment, repeat quarterly.

## Tags are a control, not documentation

Cost allocation only works if every resource is tagged **and** the tag keys are activated in
Billing. The mechanism that makes it stick is enforcement, not goodwill:

- `default_tags` in the provider block (this repo does it) covers everything Terraform makes.
- An **SCP or Config rule** covers what Terraform did not: `04-require-imdsv2` denies
  `ec2:RunInstances` without the tag policy, and Config's `required-tags` flags the rest.
- `copy_tags_to_snapshot` on RDS, and tag propagation on ASGs — otherwise the backups and the
  instances they came from cannot be reconciled.

## Budgets and anomaly detection: the two alarms that are always worth it

| Tool | Configuration | What it catches |
|---|---|---|
| AWS Budgets | monthly, 80% and 100% thresholds, to a channel someone reads | slow drift, an account growing 10% a month |
| Cost Anomaly Detection | per-service monitor, `$50` absolute threshold | the 03:00 surprise: a runaway instance or a data transfer |
| Budget action | optional: deny new instances above 120% | the only automated brake that is safe |

Anomaly detection with an absolute threshold beats a percentage: 10% of $20 is noise, 10% of
$20,000 is not, and both fire together otherwise.

## The monthly review, in five queries

```bash
# 1. the top ten services by cost, this month vs last
aws ce get-cost-and-usage --time-period Start=$(date -d '1 month ago' +%F),End=$(date +%F) \
  --granularity MONTHLY --metrics UnblendedCost --group-by Type=DIMENSION,Key=SERVICE

# 2. resources with no owner tag (the ones nobody will ever clean up)
aws resourcegroupstaggingapi get-resources --tag-filters Key=Owner \
  --query 'length(ResourceTagMappingList)'   # compare against the total
# 3. idle: unattached volumes, unassociated EIPs, stopped instances with attached EBS
# 4. snapshots older than the retention policy
# 5. the NAT data-processing line, which is the one that varies most month to month
```

The review is 20 minutes a month and it is the difference between a cloud bill that tracks
usage and a bill that tracks history.

## What cost optimisation gets wrong

- **Optimising the wrong 5%.** Storage tiering saves $40; an unindexed query driving a
  database one size class up costs $400. Look at the top three services first.
- **Committing before measuring.** A Savings Plan bought on last month's peak underutilises
  for a year.
- **Deleting backups.** The cheapest backup is the one you did not need, and the most
  expensive outage is the one with no restore point. Retention is a policy, not a cleanup.
- **Graviton/Spot without the rebuild.** Both require engineering work; a plan that ignores
  that adds a cost without a saving.
