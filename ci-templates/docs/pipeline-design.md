# Pipeline design notes

Why the pipeline looks like this, and what each decision buys.

## Stage order

```
lint -> test -> build -> security -> deploy-staging -> deploy-prod (manual)
```

- **lint and test run in parallel on the same stage.** A shellcheck failure
  should not wait behind a 12-minute integration suite.
- **build before security**, because the image scan needs an image. The
  filesystem scan (secrets, misconfig) runs in the security stage but could be
  moved earlier; it is kept together so one job owns the security verdict.
- **security gates the deploy.** A critical CVE in the image is a reason not to
  ship, not a ticket for next sprint.
- **staging deploys automatically, production is manual.** `when: manual` plus
  `resource_group` means a human decides *and* two pipelines cannot interleave.

## Why convergence checks instead of `sleep 30`

Both orchestrators are declarative and asynchronous:

- `docker stack deploy` returns as soon as the service spec is accepted. The
  tasks may still be pulling, crash-looping, or stuck on a placement constraint.
- `kubectl apply` returns when the object is persisted, not when the new pods are
  Ready.

So the components poll the actual state (`docker stack services` replica counts,
`kubectl rollout status`) and roll back on failure. Without this, the pipeline is
a lie that costs you a 03:00 rollback by hand.

## Cache strategy

| Cache | Key | Why |
|---|---|---|
| BuildKit | `buildkit-$CI_COMMIT_REF_SLUG` | branch isolation; `mode=max` keeps intermediate layers |
| npm | lockfile hash | invalidates exactly when dependencies change |
| Trivy DB | fixed key | the vuln DB is ~500MB; refetching it per job is minutes of wall clock |

Cache is not an artifact store: artifacts are `when: always` only where they are
diagnostics (trivy reports, rendered manifests on failure) and expire in a week.

## Rules, not `only/except`

Every component uses `rules:` with explicit pipeline sources:

```yaml
rules:
  - if: $CI_PIPELINE_SOURCE == "merge_request_event"
  - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  - if: $CI_COMMIT_TAG
```

Combined with a `workflow: rules:` block in the project, this prevents the
classic duplicate pipeline (branch + MR) and prevents deploy jobs from being
created on MR branches at all — `when: never` is the last rule in each deploy
component.

## Secrets

- Deploy credentials are **protected + masked** file variables, so they only
  exist in pipelines running on protected branches or tags.
- `docker login` uses `--password-stdin`, never `-p`, which would land in the job
  log and the shell history.
- The Trivy filesystem scan is configured to catch committed secrets - it runs on
  every MR, including the one that adds the secret.

## When to fork a component instead of parameterising

If a project needs a different *shape* (a matrix build over 6 services, a Helm
release with `--atomic`, a canary at 10%), fork the template into the project's
`.gitlab/` and keep the versioned component as the baseline. Inputs should stay
data, not control flow - a component with a `strategy` input that switches
between four scripts is unmaintainable and untestable.

## Runner requirements

| Component | Runner |
|---|---|
| `docker-build` | docker executor, `privileged = true` (dind), enough disk for buildx cache |
| `deploy-swarm` | network reachability to the manager, SSH key |
| `deploy-k8s` | kubeconfig with rights to the target namespace; `alpine/k8s` image bundles kubectl+kustomize |
| `security-scan` | no privileges, but needs egress to the Trivy DB |
