# ci-templates

GitLab CI/CD components that encode the gates I refuse to skip: lint, test,
build with cache, scan with a failing threshold, deploy with real rollback.

Components (not legacy `.gitlab-ci.yml` snippets) so a project gets a versioned,
input-driven job with one line — and can pin it:

```yaml
include:
  - component: $CI_SERVER_FQDN/poriyakhoshhemmat-design/ci-templates/docker-build@1.0.0
    inputs:
      image_name: "$CI_REGISTRY_IMAGE/api"
      dockerfile: docker/Dockerfile
```

## Components

| Component | What it does | Fails the pipeline when |
|---|---|---|
| `node-test` | install with lockfile cache, lint, test, coverage + junit artifacts | tests or lint fail |
| `shellcheck` | lints every `*.sh` under `paths` at the given severity | any finding at/above `severity` |
| `docker-build` | BuildKit buildx, local cache, provenance + SBOM, SHA tag, optional `:latest` on the default branch | build fails |
| `security-scan` | Trivy filesystem (vuln/secret/misconfig) + image scan | a finding at/above `THRESHOLD` |
| `deploy-swarm` | `docker stack deploy --prune`, waits for convergence, **rolls back on timeout or failed healthcheck** | stack does not converge or the endpoint stops answering 200 |
| `deploy-k8s` | kustomize render, `kubectl diff`, apply, `rollout status` | rollout does not complete in `rollout_timeout` |

`examples/.gitlab-ci.yml` wires all six into one pipeline with a staging
auto-deploy and a manual production gate.

## Design rules behind this repo

1. **Deploys verify themselves.** `docker stack deploy` and `kubectl apply` both
   return 0 while the service is still crash-looping. Every deploy job waits for
   convergence and rolls back on its own, so "green pipeline, broken env" stops
   being possible.
2. **Security gates fail closed.** Trivy runs with `--exit-code 1` and a severity
   threshold. A scanner that only reports is a scanner nobody reads.
3. **One cache per commit ref** (build) or per lockfile (test). Caches that never
   miss get slower every week.
4. **`resource_group` on every deploy job.** Two pipelines cannot deploy to the
   same environment concurrently — the second one queues instead of racing.
5. **Pinned tool images.** `docker:27.1.1-cli`, `trivy:0.54.1`, `alpine/k8s:1.30.4`.
   `:latest` in a pipeline is an unpinned dependency.

## Local validation

```bash
bash scripts/validate.sh
```

Checks YAML syntax, that every template declares `spec.inputs` with at least one
job carrying a `script:`, runs `shellcheck`, and `bash -n` on the inline shell.
This repo's own `.gitlab-ci.yml` runs the same script, so the templates are
tested by a pipeline built from a template.

## Required variables per deployment target

| Variable | Type | Used by |
|---|---|---|
| `KUBE_CONFIG` | file, base64 | `deploy-k8s` |
| `SWARM_SSH_KEY` | file | `deploy-swarm` (when `swarm_manager` is an `ssh://` URL) |
| `CI_REGISTRY_USER` / `CI_REGISTRY_PASSWORD` | protected | both deploy components, `docker-build` |

Mark them **protected** and **masked**; a deploy credential in an unprotected
variable is reachable from any feature branch pipeline.

## Extending

Copy `templates/<name>/template.yml`, keep the `spec:` block, and add the job.
Input interpolation is `$[[ inputs.name ]]` — do not use `${VAR}`, which GitLab
resolves at pipeline creation from the environment, not from the component's
inputs.

## License

MIT
