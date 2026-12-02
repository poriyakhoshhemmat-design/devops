# 02 — identity: Workload Identity Federation, service accounts, and the key that must not exist

## The credential hierarchy, best to worst

| Mechanism | Lifetime | Blast radius if leaked | Use |
|---|---|---|---|
| **Workload Identity** (GKE) | pod lifetime | that pod's permissions | workloads on GKE |
| **Workload Identity Federation** (CI, on-prem) | minutes | the federation's condition | GitHub Actions, GitLab CI, AWS, Azure |
| attached service account (VM) | instance lifetime | that SA's permissions from that VM | VMs, but prefer a dedicated SA per workload |
| **service account key (JSON)** | **forever** | everything the SA can do, from anywhere | **never** — banned by org policy |
| user OAuth token | 1 hour | your permissions | humans, via `gcloud auth login` |

`policies/org/01-disable-sa-key-creation.yaml` enforces the ban at the org level, which is
stronger than a process: there is no project in which someone can quietly make one.

## Workload Identity Federation for GitHub Actions

The GCP equivalent of the AWS OIDC trust, and it has the same trap: **without an attribute
condition, any repository in the world can mint a token for your pool.**

```bash
# 1. the pool - one per trust boundary, not one per repo
gcloud iam workload-identity-pools create github \
  --location=global --project=prj-bootstrap

# 2. the provider, with an explicit condition
gcloud iam workload-identity-pools providers create-oidc github-actions \
  --location=global --workload-identity-pool=github \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.ref=assertion.ref" \
  --attribute-condition="assertion.repository=='poriyakhoshhemmat-design/devops' && assertion.ref=='refs/heads/main'" \
  --project=prj-bootstrap

# 3. the service account, assumable only by that subject
gcloud iam service-accounts add-iam-policy-binding deployer@prj-bootstrap.iam.gserviceaccount.com \
  --role=roles/iam.workloadIdentityUser \
  --member="principal://iam.googleapis.com/projects/<num>/locations/global/workloadIdentityPools/github/subject/repo:poriyakhoshhemmat-design/devops:ref:refs/heads/main"
```

The `member` is a **principal:// URI**, not a service account email — that is the part people
get wrong, and the error (`does not have permission to impersonate`) does not say why.

In the workflow, no secret is stored at all:

```yaml
permissions:
  id-token: write      # the token GitHub mints
  contents: read
jobs:
  deploy:
    steps:
      - uses: google-github-actions/auth@v2
        with:
          workload_identity_provider: projects/123/locations/global/workloadIdentityPools/github/providers/github-actions
          service_account: deployer@prj-bootstrap.iam.gserviceaccount.com
```

## IAM conditions: scoped grants rather than new roles

A condition narrows a binding by attribute — resource name, request time, or a tag:

```yaml
bindings:
  - role: roles/storage.objectViewer
    members: ["group:analysts@example.com"]
    condition:
      title: "only the analytics bucket"
      expression: 'resource.name.startsWith("projects/_/buckets/acme-analytics/objects/")'
```

Three condition types worth knowing: `resource.name` / `resource.type` (what), `request.time`
(when — used for temporary access that expires on its own), and `resource.matchTag` (tag-based
access, which is how you grant by ownership without listing projects).

**The limitation:** conditions are not evaluated on every API. A condition on a role that is
not covered by the service's IAM surface is silently ignored. Test with
`gcloud policy-troubleshoot iam` before relying on it.

## Service account design

| Rule | Why |
|---|---|
| one SA per workload, named for it (`gke-shop-api`) | a shared SA makes Cloud Audit Logs useless: you see "the SA did it" |
| no `roles/editor`, ever | it is a superset of ~2000 permissions, and it is what the default SA gets |
| no SA with `roles/iam.serviceAccountTokenCreator` on itself | that is a privilege escalator (it can mint tokens for any SA it can act as) |
| disable the default compute SA | `policies/org/03` removes its Editor grant; also `gcloud compute project-info update --no-default-service-account` on new projects |
| `iam.serviceAccountUser` on a specific SA, not the project | the project-scoped grant lets someone run as *any* SA in the project |

## Impersonation, the auditable path for humans

```bash
# no key, no download, and every action appears as the target SA in the audit log
gcloud auth impersonate-service-account deployer@prj.iam.gserviceaccount.com \
  --impersonate-service-account=deployer@prj.iam.gserviceaccount.com
```

`gcloud` needs `roles/iam.serviceAccountTokenCreator` on the SA and an MFA'd session. That is
strictly better than a key file: it expires, cannot be copied, and is logged.

## What breaks

| Symptom | Cause |
|---|---|
| `Permission iam.serviceAccounts.getAccessToken denied` | the caller lacks `serviceAccountTokenCreator` on **that** SA (or has it on the project, which is a different, weaker thing) |
| WIF fails with `Invalid value for "aud"` | the provider's allowed audience does not include the token's `aud` (`https://iam.googleapis.com/projects/<num>/locations/global/workloadIdentityPools/<pool>/providers/<provider>`) |
| WIF works locally, fails in CI | the attribute condition matches `refs/heads/main` and the workflow runs on a tag or a PR merge ref |
| `403` on a bucket that IAM allows | uniform bucket-level access is on and the grant is at object-ACL level, or a VPC-SC perimeter blocks it |
| A new SA cannot do anything | propagation: IAM changes take up to ~7 minutes on the read path. Wait before debugging |
| `constraint iam.disableServiceAccountKeyCreation violated` | working as intended — migrate to WIF or impersonation |
