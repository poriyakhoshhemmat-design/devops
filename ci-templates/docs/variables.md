# Component input reference

Every component accepts inputs; all have defaults except the ones marked
required. Inputs are resolved **before** the pipeline is created, so a typo in
an input name is a pipeline error, not a silent default.

## docker-build

| Input | Default | Notes |
|---|---|---|
| `stage` | `build` | stage must exist in the including project |
| `image_name` | *required* | no tag; tag is `$CI_COMMIT_SHORT_SHA` |
| `dockerfile` | `Dockerfile` | path relative to the repo root |
| `context` | `.` | build context |
| `target` | `""` | multi-stage target, useful for `dev`/`runtime` split |
| `platforms` | `linux/amd64` | `linux/amd64,linux/arm64` needs QEMU on the runner |
| `build_args` | `""` | space separated `KEY=VALUE` |
| `tag_latest` | `false` | only applies on the default branch, never on tags |
| `push` | `true` | `false` = build only (MR validation without registry writes) |
| `rules_default_branch` | `main` | branch name used for the `:latest` decision |
| `job_name` | `docker-build` | change it to include the component twice |

## node-test

| Input | Default |
|---|---|
| `stage` | `test` |
| `node_image` | `node:22.6-alpine` |
| `install_command` | `npm ci --no-audit --no-fund` |
| `lint_command` | `npm run lint` |
| `test_command` | `npm run test -- --reporter=dot` |
| `coverage_path` | `coverage/lcov.info` |
| `job_name` | `test` |

## shellcheck

| Input | Default | Notes |
|---|---|---|
| `stage` | `lint` | |
| `paths` | `scripts` | recursively scanned for `*.sh` / `*.bash` |
| `exclude` | `""` | substring matched against the filename |
| `severity` | `warning` | `error` is the minimum that still catches real bugs |
| `job_name` | `shellcheck` | |

## security-scan

| Input | Default | Notes |
|---|---|---|
| `stage` | `security` | |
| `image_ref` | `""` | empty disables the image job, filesystem scan still runs |
| `severity_threshold` | `HIGH,CRITICAL` | Trivy `--severity` |
| `scan_filesystem` | `true` | |
| `job_prefix` | `""` | namespace when the component is included twice |

## deploy-swarm

| Input | Default | Notes |
|---|---|---|
| `stage` | `deploy` | |
| `environment` | `production` | GitLab environment name + `resource_group` |
| `stack_name` | *required* | `docker stack` name |
| `compose_file` | `deploy/stack.yml` | must use `image: ${STACK_IMAGE_TAG}` |
| `swarm_manager` | `""` | `ssh://user@mgr1` or `tcp://...` |
| `deploy_timeout` | `300` | seconds to reach full replica count |
| `healthcheck_url` | `""` | polled for 200 after convergence; failure triggers rollback |
| `when_stage` | `manual` | use `on_success` for staging |
| `job_name` | `deploy` | |

## deploy-k8s

| Input | Default | Notes |
|---|---|---|
| `stage` | `deploy` | |
| `environment` | `production` | |
| `namespace` | *required* | must already exist (see kubernetes `kubernetes/platform/namespaces.yaml`) |
| `deployment` | *required* | verified with `rollout status` |
| `kind` | `deployment` | or `statefulset` |
| `manifest_path` | `apps/overlays` | kustomize root |
| `overlay` | `prod` | overlay directory name |
| `kube_context` | `""` | when the kubeconfig holds several clusters |
| `rollout_timeout` | `300s` | passes through to `kubectl rollout status` |
| `when_stage` | `manual` | |
| `job_name` | `deploy-k8s` | |
