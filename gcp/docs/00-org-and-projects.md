# 00 — the org, folders and projects

## The hierarchy is the access model

```
Organization (example.com)
├── Folders: by environment or by business unit — pick ONE axis, never mix
│   ├── fldr-prod
│   │   ├── prj-acme-prod-app        ← workloads
│   │   ├── prj-acme-prod-data       ← Cloud SQL, GCS
│   │   └── prj-acme-prod-network    ← shared VPC host
│   ├── fldr-nonprod
│   └── fldr-sandbox                 ← no budget guard, no prod data, disposable
└── Policies inherit DOWN this tree
```

IAM bindings and org policies set at a folder apply to every project under it, including
projects created later. That is the mechanism that makes "every project is compliant by
default" true — and the reason to keep the tree shallow: three levels of inheritance is
already hard to reason about, five is a mystery.

**Pick one axis.** Environment (`prod`/`nonprod`) or business unit (`payments`/`search`).
Mixing them gives a matrix, and a matrix of folders means every policy question has two
answers.

## Why projects are cheap, and should be numerous

| Boundary | What a project isolates |
|---|---|
| billing | cost attribution is per project by construction |
| quota | a runaway job exhausts *its* CPU quota, not the platform's |
| IAM | no cross-project trust unless explicitly granted |
| API enablement | the audit project can have `cloudaudit` on and nothing else |
| deletion | a project delete removes its resources; a folder delete removes many |

The practical shapes:

| Pattern | Projects |
|---|---|
| smallest sane setup | 4: `bootstrap` (Terraform state + CI identity), `prod`, `nonprod`, `audit` |
| with shared VPC | +1 `network` host project, service projects attach to it |
| per-team | one per team per environment — 30-project quota is the default, raise it early |
| per-service | only if the service has its own compliance or billing requirement; otherwise it is churn |

The **bootstrap project** deserves its own line: it holds the state bucket and the CI service
account, and it is the one project whose IAM is small enough to audit by eye.

## The project factory

Do not create projects by hand. The factory is code, and it does four things a human forgets:

1. **Enables APIs** — a project with no APIs is a project whose first `apply` fails on a
   random service.
2. **Attaches a budget** — with thresholds at 80/100/150%, to a channel someone reads.
3. **Applies labels** — `environment`, `owner`, `cost-center`, which the billing export needs.
4. **Enforces the baseline org policies** — and fails the apply if a critical one is in
   `dryRun`, because "we will enforce it next sprint" is how a control is forgotten.

```hcl
module "project" {
  source = "../../modules/project"

  project_id    = "prj-acme-${var.environment}-app"
  folder_id     = var.folder_id
  billing_account = var.billing_account

  apis = ["container.googleapis.com", "sqladmin.googleapis.com", "secretmanager.googleapis.com"]

  labels = { environment = var.environment, owner = "platform" }
}
```

## Deletion protection, in three layers

A project delete is unrecoverable after 30 days. Three independent brakes, because the
mistake is usually a typo in a loop:

| Layer | Control |
|---|---|
| the resource | `deletion_protection = true` on Cloud SQL and GKE |
| the project | `gcloud projects delete` requires typing the project id |
| the org | a folder-level IAM deny of `resourcemanager.projects.delete` for all humans |

The third is the one people skip, and the one that actually stops the 03:00 accident.

## What breaks

| Symptom | Cause |
|---|---|
| `PERMISSION_DENIED: The caller does not have permission` on a new project | the API the resource needs is not enabled, and the error names the caller instead of the API |
| `FAILED_PRECONDITION: Billing account not found` | the project was created without billing linked |
| An org policy applies that nobody expected | it is set at a parent folder; `gcloud resource-manager org-policies list --project=X` shows the effective set, not where it came from |
| Cannot create a project | the 30-project quota under the org, or `iam.allowedPolicyMemberDomains` blocking the identity |
| A shared VPC attach fails | the service project must have `compute.instances.*` granted by the host project's `roles/compute.xpnAdmin` holder |
