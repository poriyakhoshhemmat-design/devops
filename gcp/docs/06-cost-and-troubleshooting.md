# 06 — cost and troubleshooting

## The cost model, in the order it surprises people

| Item | Shape | Why it is invisible |
|---|---|---|
| **BigQuery bytes scanned** | ~€6/TB, and `SELECT *` on a wide table is the multiplier | it is a query, not a resource |
| **Network egress** | cross-region inside the same VPC is billed; intercontinental is ~€0.08/GB | "it's one VPC, so it's internal" |
| **NAT data processing** | ~€0.045/GB, plus IP reservation | same shape as AWS, and PGA only removes *Google* traffic |
| **GCS minimum storage duration** | Nearline 30d, Coldline 90d, Archive 365d | a lifecycle-delete pays the minimum |
| **persistent disk IOPS** | `pd-ssd` is priced partly on provisioned IOPS | an oversized disk for a quiet VM |
| **GKE cluster management fee** | ~€0.10/hour per cluster (one free zonal cluster per billing account) | per cluster, not per node — 5 small clusters cost more than 1 large |
| **idle Cloud SQL** | billed on the instance, not the queries | a dev instance left up over Christmas |

The BigQuery one deserves the emphasis: a single careless query on a 50 TB table is ~€300, and
it returns instantly, so nothing feels expensive. `maximum_bytes_billed` on the project is the
only control that works, because it fails instead of billing.

## Committed use and sustained use

- **Sustained use discounts** are automatic: the more of the month a VM runs, the cheaper the
  marginal hour (up to 30% off). Nothing to buy.
- **Committed use discounts (CUDs)**: 1 or 3 years, resource-based (vCPU/memory) or
  spend-based for some services. ~25–50% off. The break-even is ~70% utilisation of the
  commitment — below that, on-demand is cheaper.

Because sustained-use applies automatically, the CUD calculation must use **post-SUD** prices.
Buying a commitment sized on list price overbuys by roughly the discount you already had.

## The five queries that find the money

```bash
# 1. cost by project and service, this month
gcloud billing accounts list
#   then export billing to BigQuery and query it - the console is for eyeballing, not analysis
bq query --use_legacy_sql=false '
SELECT project.id, service.description, SUM(cost) AS eur
FROM `billing.gcp_billing_export_v1_XXXX`
WHERE invoice.month = FORMAT_DATE("%Y%m", CURRENT_DATE())
GROUP BY 1,2 ORDER BY eur DESC LIMIT 20'

# 2. the biggest BigQuery scans in the last week (the cheapest optimisation there is)
bq query --use_legacy_sql=false '
SELECT user_email, ROUND(SUM(total_bytes_processed)/1e12, 3) AS tb, COUNT(*) AS jobs
FROM `region-eu`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
WHERE creation_time > TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
GROUP BY 1 ORDER BY tb DESC LIMIT 10'

# 3. disks nobody attached
gcloud compute disks list --filter='-users:*' --format='value(name,sizeGb,zone)'

# 4. external IPs (should be zero; each is billed and is an attack surface)
gcloud compute addresses list --format='value(name,address,status)'

# 5. buckets with no lifecycle policy (they only grow)
gcloud storage buckets list --format='value(name)' | while read -r b; do
  gcloud storage buckets describe "gs://$b" --format='value(lifecycle_config.rule.len())'
done
```

## Troubleshooting: the errors that read as something else

| Symptom | What it actually is |
|---|---|
| `PERMISSION_DENIED: Permission X denied on resource Y` for a role that clearly has X | an org policy (list with `gcloud resource-manager org-policies list --project=X`), or VPC-SC |
| A 403 that names a *different* service than the one you called | a VPC-SC perimeter: the error comes from the perimeter, not the API |
| `googleapi: Error 403: Required 'compute.subnetworks.use' permission` on a Shared VPC | you have `networkUser` on the *host* project but not on that specific subnet |
| Terraform: `Error 403: Required 'compute.instances.create' ... "constraints/compute.vmExternalIpAccess"` | the org policy is doing its job; give the VM no external IP and use Cloud NAT |
| `Error 429: Quota exceeded for quota metric 'X'` | a *project* quota, raised per project per region, and propagation takes minutes |
| GKE pods `ImagePullBackOff` from Artifact Registry | the node SA (or Workload Identity SA) lacks `roles/artifactregistry.reader` **on the repository**, not the project |
| GKE `0/N nodes available: Insufficient cpu` on Autopilot | the pod requests more than Autopilot's max node size (32 vCPU/128 GB by default) |
| Cloud SQL cannot be reached from a GKE pod | the instance has a public IP and the pod has none; use the **private IP** and make sure the subnet has PGA... which SQL private IP does not use — connect via the VPC (private services access), not PGA |
| `instance is not authorized to use this service account` | the SA is attached but the VM's service account lacks `roles/iam.serviceAccountUser` |
| `dial tcp ... i/o timeout` to a Google API from a private VM | Private Google Access is off on that subnet |
| `Error 409: already exists` after a failed apply | a resource was created but state was not written; `tofu import` it rather than deleting by hand |
| `invalid_grant: Invalid JWT` in WIF | clock skew, or the token's `aud` is not the provider's expected audience |

## The debugging order for GCP

1. **Who am I** — `gcloud auth list`, and specifically *which* identity the workload uses (a
   pod's SA is not the node's SA, and a CI job's is not the runner's).
2. **What policy says no** — IAM first (`gcloud projects get-iam-policy`), then org policy,
   then VPC-SC. The third is the one that produces a 403 with no IAM explanation.
3. **API enabled?** — `gcloud services list --enabled`. A missing API returns
   `PERMISSION_DENIED` or `SERVICE_DISABLED`, and the second one is obvious only if you look.
4. **Where does the packet go** — VPC-SC first (if configured), then firewall, then NAT/PGA.
5. **Read the audit log, not the metric** — `gcloud logging read 'protoPayload.status.code=7'`
   shows the denied calls with the principal that made them.

The most common single cause across all of it: **the identity is not the one you think it is.**
