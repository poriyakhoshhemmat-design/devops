# gcp

The GCP half. Where AWS gives you primitives and expects you to assemble them, GCP gives you
a **resource hierarchy** with policies inherited down it — and that difference decides most of
the design. The things that bite here are different too: a project is a billing and trust
boundary, a service account key is a permanent credential that should not exist, and
`0.0.0.0/0` is not how you get to the internet, Cloud NAT is.

```
gcp/
├── terraform/
│   ├── modules/network/     VPC (global), regional subnets, Cloud NAT, Private Google Access
│   ├── modules/project/     the project factory: APIs, budget, labels, org policies
│   └── environments/prod/   the composition: provider, GCS backend, module calls
├── policies/
│   └── org/                 org policy constraints: no SA keys, no public buckets, no default SA
├── scripts/                 preflight, org-policy check, project-inventory audit
├── runbooks/                regional failover, leaked service-account key
├── docs/                    the seven documents below
└── Makefile
```

## The documents

| Doc | Question |
|---|---|
| [00-org-and-projects](docs/00-org-and-projects.md) | the hierarchy, and why projects are cheap on purpose |
| [01-network](docs/01-network.md) | global VPC, shared VPC, Cloud NAT, Private Google Access, PSC |
| [02-identity](docs/02-identity.md) | Workload Identity Federation, service accounts, IAM conditions, why keys are banned |
| [03-gke](docs/03-gke.md) | Autopilot vs Standard, Workload Identity, Binary Authorization, release channels |
| [04-data](docs/04-data.md) | Cloud SQL HA, Spanner vs Cloud SQL, GCS retention/lock, BigQuery cost |
| [05-security](docs/05-security.md) | VPC Service Controls, SCC, org policies as the primary control |
| [06-cost-and-troubleshooting](docs/06-cost-and-troubleshooting.md) | egress, CUDs, BigQuery scans — and the errors that waste an hour |

## Executable here

Same honesty as `aws/`: no credentials exist in this environment, and **nothing has been
applied to a project**.

| Command | What it tells you |
|---|---|
| `tofu init -backend=false && tofu validate` | the modules and composition are type-correct against the real `google` provider |
| `tofu fmt -check -recursive` | canonical formatting |
| `scripts/preflight.sh` | exits **2** when `gcloud` or credentials are absent, after printing the checks it could not run |

The org policies themselves can only be checked by applying them — the failure mode is a
constraint id that does not exist for your org, and `gcloud resource-manager org-policies
describe` is the thing that answers it.

## Order of operations

```bash
# 1. the org policies first - they are what stops the next mistake, not the last one
gcloud resource-manager org-policies set-policy policies/org/disable-sa-key-creation.yaml

# 2. a project, from the factory
cd terraform/environments/prod
cp prod.tfvars.example prod.tfvars
tofu init -backend-config="bucket=<state-bucket>" -backend-config="prefix=gcp/prod"
tofu plan -var-file=prod.tfvars

# 3. network
# 4. GKE, with Workload Identity - never node-level service account keys
```

## The three differences worth internalising

1. **Policies inherit down the hierarchy** (org → folder → project → resource). A single org
   policy can make service-account keys impossible everywhere, which is a stronger and simpler
   control than an AWS SCP that has to be attached per OU.
2. **A VPC is global; a subnet is regional.** A subnet in `europe-west1` is reachable from a
   VM in `europe-west4` without peering — and that cross-region traffic is billed as egress.
3. **Projects are cheap** (a few per team is normal), so the standard is many small projects
   with clear ownership, not one large one. The quota is 30 by default under an org and can be
   raised; the real limit is the discipline of naming them.
