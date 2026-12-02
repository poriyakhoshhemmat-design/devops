# Runbook — regional failover

**Trigger:** a GCP regional incident affecting the primary region, and the service's RTO has
been exceeded. **Not a trigger:** a single zone — a regional GKE cluster and Cloud SQL
`REGIONAL` absorb that.

---

## 0. The decision, in four questions

| Question | If no |
|---|---|
| Is the cross-region replica actually lagging by seconds, not hours? | failover loses more than the RPO |
| Is there a DR subnet, NAT and cluster already declared in Terraform? | a failover that requires building infrastructure is a project, not a runbook |
| Does the DR region have the org policies applied? | `gcp.resourceLocations` may forbid it — check before, not during |
| Is the failure regional, or our project? | a project-scoped quota problem does not justify a regional move |

Record the decision and the timestamp in the incident channel **before** the first command.

## 1. Network

The DR subnet already exists (`prod-<dr-region>-nodes` in the composition) but has **no Cloud
NAT** — the module creates NAT only in the primary region. That is deliberate: an idle NAT IP
is billed monthly.

```bash
# 1a. stand up NAT in DR (the router is created by the module; NAT is not)
gcloud compute routers create acme-prod-router-dr --region=europe-west4 --network=acme-prod
gcloud compute routers nats create acme-prod-nat-dr --router=acme-prod-router-dr \
  --region=europe-west4 --nat-all-subnet-ip-ranges --auto-allocate-nat-external-ips

# 1b. confirm Private Google Access on the DR subnet (free, and needed for image pulls)
gcloud compute networks subnets describe prod-europe-west4-nodes --region=europe-west4 \
  --format='value(privateIpGoogleAccess)'
```

Doing this with a short `tofu apply -target=module.network` in the DR workspace is better than
`gcloud` commands, if the workspace exists — it keeps the drift out of the picture. If it does
not exist, that is the finding for the postmortem.

## 2. Database

```bash
# Cloud SQL: promote the cross-region replica (irreversible - it stops replicating)
gcloud sql instances promote-replica prod-db-dr --region=europe-west4

# watch the state, do not poll the console
gcloud sql instances describe prod-db-dr --region=europe-west4 \
  --format='value(state)'      # RUNNABLE

# immediately: confirm backups are now running in DR
gcloud sql instances patch prod-db-dr --region=europe-west4 --backup-start-time=02:00
```

A promoted replica with backups disabled has no protection — the `patch` above is not
optional, and it is the step that gets skipped in a hurry.

## 3. GKE

```bash
# scale the DR node pool to production size
gcloud container clusters resize acme-prod-dr --region=europe-west4 \
  --node-pool=default-pool --num-nodes=6 --quiet

# the workloads come from GitOps / helmfile pointed at the DR context; do not `kubectl apply`
# from a laptop, because then nobody can say what is running
kubectl --context acme-prod-dr -n shop rollout status deploy/shop-api

# the failure that looks like a broken cluster: images cannot be pulled
kubectl --context acme-prod-dr -n shop get events --field-selector reason=Failed \
  | grep -i 'pull\|artifact'
```

Artifact Registry is **regional or multi-regional**. A cluster in `europe-west4` pulling from a
`europe-west1` repository works but is billed as cross-region egress and adds latency; a
multi-regional (`eu`) repository is the design that survives this.

## 4. DNS — the cutover

```bash
# Cloud DNS: flip the record set (low TTL is the RTO floor, decided in the design)
gcloud dns record-sets update api.example.com. --zone=acme-zone --type=A --ttl=60 \
  --rrdatas=<dr-ingress-ip>

# verify from outside the DR region, so you test what users see
dig +short api.example.com
curl -sS -o /dev/null -w '%{http_code} %{time_total}\n' https://api.example.com/healthz
```

With a 60 s TTL, resolvers hold the old answer for minutes. That is the floor of the RTO and it
cannot be improved during the incident.

## 5. While DR is primary

| Item | Action |
|---|---|
| backups | confirmed running in DR (step 2) |
| budget | DR now runs at full size; the budget alert will fire. Expected, say so |
| VPC-SC | if a perimeter is in dryRun in DR, violations are logged, not blocked — verify it is enforced |
| monitoring | alerts must point at DR; a silent DR failure is worse than a loud one |
| the old region | **no failback today** — failback is a planned migration |

## 6. Failback (planned, days later)

1. Recreate the old primary as a replica of DR (`gcloud sql instances create ... --master-instance-name=prod-db-dr`).
2. Wait for lag ≈ 0 and verify a row count on both sides.
3. Maintenance window: stop writes, promote, flip DNS, resume.
4. Record the actual RTO, the actual RPO (the lag at promotion), and the steps that were wrong.

## Postmortem

The four times that matter: detection, decision, execution, verification. In GCP the second one
is usually the largest, because the org-policy and quota questions ("may I even build in that
region?") are answered by looking, and looking takes time that should have been spent in
advance.
