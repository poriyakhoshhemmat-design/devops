# 05 — security: VPC Service Controls, SCC, and why org policy is the primary control

## The order of controls, by how much they actually stop

| Control | Stops | Cannot stop |
|---|---|---|
| **org policy** (org/folder/project) | a whole class of mistake, permanently: keys, public buckets, external IPs | an authorised principal doing something wrong |
| **IAM** (least privilege, conditions) | a stolen credential doing more than its workload | a stolen credential doing exactly its workload |
| **VPC Service Controls** | exfiltration of data out of a perimeter, even by a principal with valid credentials | access *inside* the perimeter |
| **Binary Authorization** | an unsigned image running | a signed image that is malicious |
| **Security Command Center** | nothing — it detects | — |

The first row is the one GCP does better than AWS: an org policy is inherited and
unoverrideable by a project admin, so "no service account keys" is a fact rather than a
convention.

## VPC Service Controls: the only control that survives a stolen credential

A perimeter around projects and services. Inside it, an API call with valid credentials from
*outside* the perimeter is denied — which is exactly the shape of exfiltration.

```yaml
# conceptually: a perimeter around the data projects, with the API access level
name: acme-prod-perimeter
resources:
  - projects/123456789        # prj-prod-data
restricted_services:
  - storage.googleapis.com
  - bigquery.googleapis.com
  - sqladmin.googleapis.com
access_policy:
  - from: corporate network (access level: trusted-ips)
    allow: all
  - from: anywhere else
    deny: all
```

Four consequences that decide whether it is usable:

1. **It breaks legitimate integrations** — any SaaS or external project that reads your bucket
   is now blocked. The fix is an *ingress/egress rule*, which is a reviewed exception, not a
   disabled perimeter.
2. **It applies to service accounts too.** A workload in another project calling the API from
   outside the perimeter fails, even though IAM allows it.
3. **Dry-run mode first.** `dryRun` logs violations without blocking; a week of that gives you
   the exception list for free (`scripts/check-org-policies.py` treats a critical control in
   dryRun as a finding precisely because "we'll enforce it next sprint" is how it is forgotten).
4. **The perimeter is not a firewall.** It does not stop a VM inside the perimeter from
   exfiltrating over plain internet egress — that is Cloud NAT + firewall, or an egress policy.

## Org policy vs perimeter: different jobs

| | Org policy | VPC-SC |
|---|---|---|
| granularity | a setting (on/off, list) | a boundary around projects and APIs |
| blocks | creating a key, a public bucket, an external IP | moving data out of the perimeter |
| fails | at create time, with a clear error | at API time, as a 403 that reads like IAM |
| cost | free | free, but the exceptions cost engineering time |

## SCC: what to actually turn on

| Finding source | Value |
|---|---|
| **Security Health Analytics** | misconfiguration: public buckets, open firewalls, default SA with Editor. The GCP equivalent of Security Hub controls |
| **Event Threat Detection** | log-based: leaked credentials, brute force, crypto mining |
| **Container Threat Detection** | runtime: shell in a container, a suspicious binary. Only on GKE, and it is the one that catches a live intrusion |
| **Web Security Scanner** | managed DAST against App Engine/GKE ingress — needs authorisation, same as `devsecops/dast` in this repo |
| **VM Threat Detection** | memory/process anomalies on Compute Engine |

The one that changes an incident is **Event Threat Detection**: it turns `logging` into
`detection` by matching patterns (a service account key used from an unexpected IP, an IAM
grant to an unusual principal) rather than evaluating static config.

Route findings to Pub/Sub → a function that acts, because a finding nobody reads at 03:00 is a
dashboard, not a control. The same shape as the AWS EventBridge path.

## Cloud KMS: the failure that looks like an IAM failure

A KMS key has its own IAM policy in addition to project IAM. A principal with
`roles/cloudkms.cryptoKeyEncrypterDecrypter` at the project level still needs, for some
patterns, a binding on the key itself:

```bash
gcloud kms keys get-iam-policy <key> --keyring=<ring> --location=<l>
```

The symptom is `PERMISSION_DENIED: Permission 'cloudkms.cryptoKeyVersions.useToDecrypt'
denied on resource` while pointing at the *data* operation — the same trap as the AWS KMS key
policy, with the same debugging path.

## Secret Manager, done correctly

| Practice | Why |
|---|---|
| one secret per credential, per environment | a shared secret is a shared blast radius, and rotation becomes a coordinated outage |
| **rotation via a Pub/Sub notification + a job**, not by hand | the only rotation that happens is the automated one |
| versions kept, and `destroy` on the old version after verification | an old version left enabled is a credential left valid |
| `secretAccessor` per secret, not on the project | project-level access means every secret in the project |
| never in a ConfigMap or an env var of a long-running pod without rotation handling | the pod reads the value once and keeps it |

## The ten-minute audit that finds most real problems

```bash
# public buckets that should not exist (org policy makes this empty; if it is not, the
# policy is not applied where you think)
gcloud storage buckets list --format='value(name)' | while read -r b; do
  gcloud storage buckets describe "gs://$b" --format='value(iamConfiguration.publicAccessPrevention)'
done | sort | uniq -c

# service accounts with keys (should be zero)
gcloud iam service-accounts list --format='value(email)' | while read -r sa; do
  gcloud iam service-accounts keys list --iam-account="$sa" --managed-by=user --format='value(name)'
done

# firewall rules open to the world
gcloud compute firewall-rules list --filter='sourceRanges:0.0.0.0/0 AND direction:INGRESS' \
  --format='table(name,allowed[].map().firewall_rule().list())'

# VMs with external IPs (should be zero under the org policy)
gcloud compute instances list --format='value(name,networkInterfaces[0].accessConfigs[0].natIP)' \
  | awk '$2 != ""'
```
